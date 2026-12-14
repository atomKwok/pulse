import Foundation

/// Account refresh runs independently of session monitoring.
@MainActor
final class UsageStore: ObservableObject {
    @Published private(set) var snapshots: [AgentKind: AgentUsageSnapshot]
    @Published private(set) var lastSuccess: [AgentKind: Date] = [:]
    @Published private(set) var lastUpdated: Date?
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
    private var pendingRefreshAgents: Set<AgentKind> = []
    private var preservedFailureCounts: [AgentKind: Int] = [:]

    init(
        probes: [AgentKind: any UsageProbing] = [
            .claude: ClaudeAccountUsage(),
            .codex: CodexUsageProbe(),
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

    /// Triggers a one-off refresh. `.manual` re-resolves credentials from
    /// scratch (re-attempting previously denied Keychain access) and clears the
    /// cached-value preservation so stale numbers can't mask a fixed login.
    func refresh(
        trigger: RefreshTrigger = .automatic,
        agents requestedAgents: [AgentKind]? = nil
    ) async {
        guard !isRefreshing else {
            if let requestedAgents {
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
        let shouldForceCredentialRefresh = trigger == .manual
        let previous = snapshots

        if shouldForceCredentialRefresh {
            // Keep showing the current numbers while the fetch runs — blanking
            // to a loading placeholder mid-refresh makes the dropdown collapse
            // and re-expand. The merge below still replaces them wholesale.
            for agent in agents {
                preservedFailureCounts[agent] = 0
            }
        }

        let fetched = await withTaskGroup(of: (AgentKind, AgentUsageSnapshot).self) { group in
            for agent in agents {
                guard let probe = probes[agent] else { continue }
                group.addTask {
                    (agent, await probe.fetch(trigger: trigger))
                }
            }

            var results: [AgentKind: AgentUsageSnapshot] = [:]
            for await (agent, snapshot) in group {
                results[agent] = snapshot
            }
            return results
        }

        var anyFresh = false
        for agent in agents {
            guard activeAgentsProvider().contains(agent), let current = fetched[agent] else { continue }
            let previousSnapshot = previous[agent] ?? .loading(agent)

            let result = UsageSnapshotMerger.merge(
                previous: previousSnapshot,
                current: current,
                preservedFailureCount: preservedFailureCounts[agent, default: 0],
                shouldPreservePrevious: !shouldForceCredentialRefresh
            )

            if result.preservedPrevious {
                preservedFailureCounts[agent, default: 0] += 1
            } else {
                preservedFailureCounts[agent] = 0
            }

            if result.hasFreshUsageData { lastSuccess[agent] = Date() }
            if snapshots[agent] != result.snapshot { snapshots[agent] = result.snapshot }
            anyFresh = anyFresh || result.hasFreshUsageData
        }

        let now = Date()
        lastRefreshAttemptedAt = now
        if anyFresh {
            lastUpdated = now
        }

        refreshingAgents = []
        isRefreshing = false
        startRefreshLoop()

        let pendingAgents = activeAgentsProvider().filter {
            pendingRefreshAgents.contains($0)
        }
        pendingRefreshAgents = []
        if !pendingAgents.isEmpty {
            await refresh(agents: pendingAgents)
        }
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
