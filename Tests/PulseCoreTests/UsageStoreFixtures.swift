import Foundation

@testable import PulseCore

/// A probe that yields a scripted sequence of snapshots (repeating the last),
/// so tests can drive multi-refresh scenarios deterministically.
final class FakeUsageProbe: UsageProbing, @unchecked Sendable {
    private let lock = NSLock()
    private var scripted: [AgentUsageSnapshot]
    private var index = 0
    private let fetchDelayNanoseconds: UInt64
    private(set) var manualTriggerCount = 0
    private(set) var fetchCount = 0

    init(
        _ scripted: [AgentUsageSnapshot],
        fetchDelayNanoseconds: UInt64 = 0
    ) {
        self.scripted = scripted
        self.fetchDelayNanoseconds = fetchDelayNanoseconds
    }

    func fetch(trigger: RefreshTrigger) async -> AgentUsageSnapshot {
        if fetchDelayNanoseconds > 0 {
            try? await Task.sleep(nanoseconds: fetchDelayNanoseconds)
        }
        return next(trigger)
    }

    private func next(_ trigger: RefreshTrigger) -> AgentUsageSnapshot {
        lock.lock()
        defer { lock.unlock() }
        fetchCount += 1
        if trigger == .manual {
            manualTriggerCount += 1
        }
        let snapshot = scripted[min(index, scripted.count - 1)]
        index += 1
        return snapshot
    }
}

enum UsageStoreFixtures {
    static func usage(
        _ agent: AgentKind,
        fiveHour: Double,
        weekly: Double,
        detail: String? = nil
    ) -> AgentUsageSnapshot {
        AgentUsageSnapshot(
            agent: agent,
            fiveHour: UsageWindow(kind: .fiveHour, usedPercentage: fiveHour, resetsAt: nil, message: nil),
            weekly: UsageWindow(kind: .weekly, usedPercentage: weekly, resetsAt: nil, message: nil),
            detail: detail
        )
    }

    static func failure(_ agent: AgentKind, message: String) -> AgentUsageSnapshot {
        .failure(agent, message: message)
    }

    // MARK: - Merge logic (pure)

    static func mergePreservesPrevious(
        previous: AgentUsageSnapshot,
        current: AgentUsageSnapshot,
        preservedFailureCount: Int = 0,
        shouldPreservePrevious: Bool = true
    ) -> UsageSnapshotMerger.Result {
        UsageSnapshotMerger.merge(
            previous: previous,
            current: current,
            preservedFailureCount: preservedFailureCount,
            shouldPreservePrevious: shouldPreservePrevious
        )
    }

    // MARK: - Availability (pure)

    static func availability(for snapshot: AgentUsageSnapshot) -> UsageAvailability {
        UsageAvailabilityClassifier.status(for: snapshot).availability
    }

    // MARK: - Store scenarios (MainActor)

    @MainActor
    static func makeStore(
        claude: [AgentUsageSnapshot],
        codex: [AgentUsageSnapshot],
        gemini: [AgentUsageSnapshot]? = nil,
        activeAgentsProvider: (@MainActor () -> [AgentKind])? = nil,
        claudeFetchDelayNanoseconds: UInt64 = 0,
        codexFetchDelayNanoseconds: UInt64 = 0
    ) -> (store: UsageStore, claudeProbe: FakeUsageProbe, codexProbe: FakeUsageProbe) {
        let claudeProbe = FakeUsageProbe(
            claude,
            fetchDelayNanoseconds: claudeFetchDelayNanoseconds
        )
        let codexProbe = FakeUsageProbe(
            codex,
            fetchDelayNanoseconds: codexFetchDelayNanoseconds
        )
        var probes: [AgentKind: any UsageProbing] = [.claude: claudeProbe, .codex: codexProbe]
        if let gemini {
            probes[.gemini] = FakeUsageProbe(gemini)
        }
        let defaultAgents: [AgentKind] = gemini == nil ? [.claude, .codex] : AgentKind.allCases
        let store = UsageStore(
            probes: probes,
            activeAgentsProvider: activeAgentsProvider ?? { defaultAgents },
            startRefreshLoop: false
        )
        return (store, claudeProbe, codexProbe)
    }

    static func ephemeralDefaults() -> UserDefaults {
        UserDefaults(suiteName: "pulse-tests-\(UUID().uuidString)")!
    }
}

extension UsageStoreFixtures {
    static func afterReset() -> AgentUsageSnapshot {
        var previous = usage(.claude, fiveHour: 95, weekly: 45)
        previous.fiveHour.resetsAt = .distantPast
        previous.weekly.resetsAt = .distantFuture
        previous.additional = [UsageWindow(kind: .opus, usedPercentage: 55, resetsAt: .distantPast)]
        return UsageSnapshotMerger.merge(previous: previous, current: .failure(.claude, message: "HTTP 429"),
                                         preservedFailureCount: 0).snapshot
    }
}
