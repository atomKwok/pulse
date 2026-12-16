import Foundation

/// Account refresh runs independently of session monitoring.
@MainActor
final class UsageStore: ObservableObject {
    @Published private(set) var snapshots: [AgentKind: AgentUsageSnapshot]
    @Published private(set) var lastSuccess: [AgentKind: Date] = [:]
    @Published private(set) var lastHistorySuccess: [AgentKind: Date] = [:]

    // The shared header is only as current as the oldest visible plan.
    var lastUpdated: Date? {
        let active = activeAgentsProvider()
        guard active.allSatisfy({ snapshots[$0]?.windows.isEmpty == false }) else { return nil }
        return active.compactMap { lastSuccess[$0] }.min()
    }

    var refreshLabel: String {
        let active = activeAgentsProvider().compactMap { snapshots[$0] }
        if active.contains(where: { $0.windows.isEmpty }) {
            if active.contains(where: { $0.fiveHour.message == "Loading…" }) { return "Checking plan limits…" }
            return active.allSatisfy { $0.windows.isEmpty } ? "Plan limits unavailable" : "Some limits unavailable"
        }
        return UsageWindowFormatter.lastUpdatedText(lastUpdated)
    }
    @Published private(set) var lastRefreshAttemptedAt: Date?
    @Published private(set) var isRefreshing = false
    var refreshInterval: TimeInterval { visible ? 60 : 300 }

    private let probes: [AgentKind: any UsageProbing]
    private let activeAgentsProvider: @MainActor () -> [AgentKind]
    private var pollingEnabled = false
    private(set) var sleeping = false

    func setSleeping(_ value: Bool) {
        sleeping = value
        refreshTask?.cancel()
        if !value { startRefreshLoop() }
    }

    private var refreshTask: Task<Void, Never>?
    private var refreshingAgents: Set<AgentKind> = []
    @Published private(set) var manualPending = false
    private var pendingRefreshAgents: Set<AgentKind> = []
    private var preservedFailureCounts: [AgentKind: Int] = [:]

    init(
        probes: [AgentKind: any UsageProbing] = [
            .claude: ClaudeAccountUsage(),
            .codex: CodexUsageProbe(),
            .gemini: GeminiUsageProbe(),
        ],
        activeAgentsProvider: @escaping @MainActor () -> [AgentKind] = {
            AgentKind.allCases
        },
        startRefreshLoop: Bool = true
    ) {
        self.probes = probes
        self.activeAgentsProvider = activeAgentsProvider

        var initial: [AgentKind: AgentUsageSnapshot] = [:]
        for agent in AgentKind.allCases {
            initial[agent] = .loading(agent)
        }
        self.snapshots = initial

        pollingEnabled = startRefreshLoop
        if startRefreshLoop {
            self.startRefreshLoop()
        }
    }

    deinit {
        refreshTask?.cancel()
    }

    var orderedSnapshots: [AgentUsageSnapshot] {
        AgentKind.allCases.compactMap { snapshots[$0] }
    }

    func snapshot(for agent: AgentKind) -> AgentUsageSnapshot {
        snapshots[agent] ?? .loading(agent)
    }

    func status(for agent: AgentKind) -> AgentUsageStatus {
        UsageAvailabilityClassifier.status(for: snapshot(for: agent))
    }

    private enum Reading: Sendable {
        case plan(AgentKind, AgentUsageSnapshot)
        case history(AgentKind, TokenHistory?)
    }

    /// Manual checks retry the client and bypass stale readings.
    func refresh(
        trigger: RefreshTrigger = .automatic,
        agents requestedAgents: [AgentKind]? = nil
    ) async {
        guard !isRefreshing else {
            if trigger == .manual {
                manualPending = true
                pendingRefreshAgents.formUnion(requestedAgents ?? activeAgentsProvider())
            } else if let requestedAgents {
                pendingRefreshAgents.formUnion(
                    requestedAgents.filter { !refreshingAgents.contains($0) }
                )
            }
            return
        }
        isRefreshing = true

        let activeAgents = activeAgentsProvider()
        let activeSet = Set(activeAgents)
        let agents = (requestedAgents ?? activeAgents).filter(activeSet.contains)
        refreshingAgents = Set(agents)
        let manual = trigger == .manual
        if manual, agents.contains(where: { probes[$0] is any HistoryProviding }) {
            await ProcessRunner.rediscover()
        }
        await withTaskGroup(of: Reading.self) { group in
            for agent in agents {
                guard let probe = probes[agent] else { continue }
                if let history = probe as? any HistoryProviding {
                    snapshots[agent]?.scanningHistory = true
                    group.addTask { .history(agent, await history.fetchHistory()) }
                }
                group.addTask { .plan(agent, await probe.fetch(trigger: trigger)) }
            }

            for await reading in group {
                switch reading {
                case let .history(agent, history):
                    snapshots[agent]?.scanningHistory = false
                    guard activeAgentsProvider().contains(agent) else { continue }
                    snapshots[agent]?.tokenHistory = history
                    if let history, !history.incomplete { lastHistorySuccess[agent] = Date() }
                case let .plan(agent, current):
                    guard activeAgentsProvider().contains(agent) else { continue }
                    publishPlan(current, for: agent, manual: manual)
                }
            }
        }
        lastRefreshAttemptedAt = Date()
        refreshingAgents = []
        isRefreshing = false
        startRefreshLoop()

        let pendingAgents = activeAgentsProvider().filter {
            pendingRefreshAgents.contains($0)
        }
        let pendingTrigger: RefreshTrigger = manualPending ? .manual : .automatic
        pendingRefreshAgents = []
        manualPending = false
        if !pendingAgents.isEmpty && !sleeping {
            await refresh(trigger: pendingTrigger, agents: pendingAgents)
        }
    }

    private func publishPlan(_ current: AgentUsageSnapshot, for agent: AgentKind, manual: Bool) {
        let now = Date()
        let previous = snapshot(for: agent)
        let recent = lastSuccess[agent].map { now.timeIntervalSince($0) < 900 } ?? false
        let result = UsageSnapshotMerger.merge(
            previous: previous, current: current,
            preservedFailureCount: manual ? 0 : preservedFailureCounts[agent, default: 0],
            shouldPreservePrevious: recent && !manual
        )
        preservedFailureCounts[agent] = result.preservedPrevious ? preservedFailureCounts[agent, default: 0] + 1 : 0
        if result.hasFreshUsageData { lastSuccess[agent] = current.measuredAt ?? now }
        var plan = result.snapshot
        if probes[agent] is any HistoryProviding {
            plan.tokenHistory = previous.tokenHistory
            plan.scanningHistory = previous.scanningHistory
        }
        if previous != plan { snapshots[agent] = plan }
    }

    @Published private var visible = false

    func setVisible(_ value: Bool) {
        guard value != visible else { return }
        visible = value
        startRefreshLoop()
    }

    // Only cancel the sleep when visibility changes. A running probe can
    // finish normally and schedule the next check at the new cadence.
    private func startRefreshLoop() {
        guard pollingEnabled, !sleeping else { return }
        refreshTask?.cancel()
        let delay = max(0, lastRefreshAttemptedAt.map { refreshInterval + $0.timeIntervalSinceNow } ?? 0)
        refreshTask = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled, let self else { return }
            self.refreshTask = nil
            await self.refresh()
        }
    }
}
