import Testing

@testable import PulseCore

@MainActor
@Suite struct UsageStoreTests {
    @Test func freshStoreDefaultsToAutomaticPolling() {
        let (store, _, _) = UsageStoreFixtures.makeStore(
            claude: [],
            codex: []
        )

        #expect(store.refreshInterval == 300)
    }

    @Test func refreshPopulatesSnapshotsAndLastUpdated() async {
        let (store, _, _) = UsageStoreFixtures.makeStore(
            claude: [UsageStoreFixtures.usage(.claude, fiveHour: 42, weekly: 67)],
            codex: [UsageStoreFixtures.usage(.codex, fiveHour: 12, weekly: 30)]
        )

        await store.refresh()

        #expect(store.snapshot(for: .claude).fiveHour.usedPercentage == 42)
        #expect(store.snapshot(for: .codex).fiveHour.usedPercentage == 12)
        #expect(store.lastUpdated != nil)
        #expect(store.lastRefreshAttemptedAt != nil)
    }

    @Test func failedRefreshUpdatesAttemptButNotLastUpdated() async {
        let (store, _, _) = UsageStoreFixtures.makeStore(
            claude: [UsageStoreFixtures.failure(.claude, message: "Claude credentials not found.")],
            codex: [UsageStoreFixtures.failure(.codex, message: "codex is not installed or not on PATH.")]
        )

        await store.refresh()

        #expect(store.lastUpdated == nil)
        #expect(store.lastRefreshAttemptedAt != nil)
        #expect(store.status(for: .claude).availability == .missingAuth)
        #expect(store.status(for: .codex).availability == .notInstalled)
    }

    @Test func transientFailureKeepsCachedNumbers() async {
        let (store, _, _) = UsageStoreFixtures.makeStore(
            claude: [
                UsageStoreFixtures.usage(.claude, fiveHour: 50, weekly: 60),
                UsageStoreFixtures.failure(.claude, message: "Claude usage endpoint returned HTTP 429."),
            ],
            codex: [UsageStoreFixtures.usage(.codex, fiveHour: 10, weekly: 20)]
        )

        await store.refresh()
        await store.refresh()

        #expect(store.snapshot(for: .claude).fiveHour.usedPercentage == 50)
        #expect(store.snapshot(for: .claude).detail?.contains("Cached:") == true)
    }

    @Test func temporaryPlanOutageKeepsRecentLimitsUntilRecovery() async {
        let unavailable = UsageStoreFixtures.failure(.claude, message: "Plan limits unavailable")
        let probe = FakeUsageProbe([
            UsageStoreFixtures.usage(.claude, fiveHour: 10, weekly: 20),
            unavailable, unavailable,
            UsageStoreFixtures.usage(.claude, fiveHour: 15, weekly: 25),
            UsageStoreFixtures.failure(.claude, message: "Sign in to Claude Code to see plan limits.")
        ])
        let store = UsageStore(probes: [.claude: probe], startRefreshLoop: false)
        await store.refresh()
        for _ in 0..<2 {
            await store.refresh()
            #expect(store.snapshot(for: .claude).source == .cached)
            #expect(store.snapshot(for: .claude).weekly.usedPercentage == 20)
        }
        await store.refresh()
        #expect(store.snapshot(for: .claude).weekly.usedPercentage == 25)
        await store.refresh()
        #expect(store.status(for: .claude).availability == .notLoggedIn)
    }

    @Test func manualRefreshForcesCredentialRefreshAndClearsCache() async {
        let (store, claudeProbe, _) = UsageStoreFixtures.makeStore(
            claude: [
                UsageStoreFixtures.usage(.claude, fiveHour: 50, weekly: 60),
                UsageStoreFixtures.failure(.claude, message: "Claude credentials not found."),
            ],
            codex: [UsageStoreFixtures.usage(.codex, fiveHour: 10, weekly: 20)]
        )

        await store.refresh()
        await store.refresh(trigger: .manual)

        // Manual refresh must not preserve the previous numbers; the real
        // failure surfaces, and the probe saw a manual trigger.
        #expect(store.snapshot(for: .claude).fiveHour.usedPercentage == nil)
        #expect(store.status(for: .claude).availability == .missingAuth)
        #expect(claudeProbe.manualTriggerCount == 1)
    }

    @Test func foregroundCadenceIsOneMinute() {
        let (store, _, _) = UsageStoreFixtures.makeStore(claude: [], codex: [])
        store.setVisible(true)
        #expect(store.refreshInterval == 60)
        store.setVisible(false)
        #expect(store.refreshInterval == 300)
    }

    @Test func concurrentRefreshIsIgnoredWhileInFlight() async {
        let (store, claudeProbe, _) = UsageStoreFixtures.makeStore(
            claude: [UsageStoreFixtures.usage(.claude, fiveHour: 42, weekly: 67)],
            codex: [UsageStoreFixtures.usage(.codex, fiveHour: 12, weekly: 30)]
        )

        async let first: Void = store.refresh()
        async let second: Void = store.refresh()
        _ = await (first, second)

        // The guard drops one of the two overlapping refreshes.
        #expect(claudeProbe.fetchCount == 1)
    }

    @Test func overlappingManualChecksCoalesceWithoutLosingManualTrigger() async {
        let probe = FakeUsageProbe([UsageStoreFixtures.usage(.claude, fiveHour: 40, weekly: 17)],
                                   fetchDelayNanoseconds: 50_000_000)
        let store = UsageStore(probes: [.claude: probe], activeAgentsProvider: { [.claude] }, startRefreshLoop: false)
        async let initial: Void = store.refresh()
        while !store.isRefreshing { await Task.yield() }
        await store.refresh(trigger: .manual)
        await store.refresh(trigger: .manual)
        #expect(store.manualPending)
        await initial
        #expect(!store.manualPending)
        #expect(probe.fetchCount == 2)
        #expect(probe.manualTriggerCount == 1)
    }

    @Test func refreshSkipsInactiveAgentProbes() async {
        let defaults = UsageStoreFixtures.ephemeralDefaults()
        let activeAgentSettings = ActiveAgentSettings(defaults: defaults)
        activeAgentSettings.setSelection(.claude)
        let (store, claudeProbe, codexProbe) = UsageStoreFixtures.makeStore(
            claude: [UsageStoreFixtures.usage(.claude, fiveHour: 42, weekly: 67)],
            codex: [UsageStoreFixtures.usage(.codex, fiveHour: 12, weekly: 30)],
            activeAgentsProvider: { activeAgentSettings.activeAgents }
        )

        await store.refresh()
        await store.refresh(trigger: .manual)

        #expect(claudeProbe.fetchCount == 2)
        #expect(codexProbe.fetchCount == 0)
    }

    @Test func reenabledAgentCanBeRefreshedWithoutPollingOthers() async {
        let defaults = UsageStoreFixtures.ephemeralDefaults()
        let activeAgentSettings = ActiveAgentSettings(defaults: defaults)
        activeAgentSettings.setSelection(.claude)
        let (store, claudeProbe, codexProbe) = UsageStoreFixtures.makeStore(
            claude: [UsageStoreFixtures.usage(.claude, fiveHour: 42, weekly: 67)],
            codex: [UsageStoreFixtures.usage(.codex, fiveHour: 12, weekly: 30)],
            activeAgentsProvider: { activeAgentSettings.activeAgents }
        )

        await store.refresh()
        activeAgentSettings.setSelection(.both)
        await store.refresh(agents: [.codex])

        #expect(claudeProbe.fetchCount == 1)
        #expect(codexProbe.fetchCount == 1)
        #expect(store.snapshot(for: .codex).fiveHour.usedPercentage == 12)
    }

    @Test func reenabledAgentRefreshWaitsForInFlightPolling() async {
        let defaults = UsageStoreFixtures.ephemeralDefaults()
        let activeAgentSettings = ActiveAgentSettings(defaults: defaults)
        activeAgentSettings.setSelection(.claude)
        let (store, claudeProbe, codexProbe) = UsageStoreFixtures.makeStore(
            claude: [UsageStoreFixtures.usage(.claude, fiveHour: 42, weekly: 67)],
            codex: [UsageStoreFixtures.usage(.codex, fiveHour: 12, weekly: 30)],
            activeAgentsProvider: { activeAgentSettings.activeAgents },
            claudeFetchDelayNanoseconds: 50_000_000
        )

        async let inFlightRefresh: Void = store.refresh()
        while !store.isRefreshing {
            await Task.yield()
        }

        activeAgentSettings.setSelection(.both)
        await store.refresh(agents: [.codex])
        await inFlightRefresh

        #expect(claudeProbe.fetchCount == 1)
        #expect(codexProbe.fetchCount == 1)
        #expect(store.snapshot(for: .codex).fiveHour.usedPercentage == 12)
    }
}

@Suite struct UsageFreshnessTests {
    @Test func transientFailureDoesNotRestoreExpiredLimits() {
        let cached = UsageStoreFixtures.afterReset()
        #expect(cached.windows.map(\.kind) == [.weekly])
        #expect(cached.source == .cached)
    }

    @MainActor @Test func planChangeReplacesRatherThanCombinesWindows() async {
        let both = UsageStoreFixtures.usage(.codex, fiveHour: 30, weekly: 55)
        var weekly = both
        weekly.fiveHour = .placeholder(.fiveHour)
        let (store, _, _) = UsageStoreFixtures.makeStore(claude: [], codex: [both, weekly],
                                                         activeAgentsProvider: { [.codex] })
        await store.refresh()
        await store.refresh()
        #expect(store.snapshot(for: .codex).windows.map(\.kind) == [.weekly])
    }
}

@MainActor @Suite struct ProgressiveUsageTests {
    private struct Probe: UsageProbing, HistoryProviding {
        let slowPlan: Bool

        func fetch(trigger: RefreshTrigger) async -> AgentUsageSnapshot {
            if slowPlan { try? await Task.sleep(for: .milliseconds(150)) }
            return UsageStoreFixtures.usage(.codex, fiveHour: 12, weekly: 30)
        }

        func fetchHistory() async -> TokenHistory? {
            if !slowPlan { try? await Task.sleep(for: .milliseconds(150)) }
            return TokenHistory(totals: [.quarter: LocalTokenUsage(output: 123)])
        }
    }

    @Test(arguments: [true, false])
    func planAndHistoryPublishIndependently(slowPlan: Bool) async {
        let store = UsageStore(probes: [.codex: Probe(slowPlan: slowPlan)],
                               activeAgentsProvider: { [.codex] }, startRefreshLoop: false)
        async let fetching: Void = store.refresh()
        while store.lastSuccess.isEmpty && store.lastHistorySuccess.isEmpty { await Task.yield() }
        let interim = store.snapshot(for: .codex)
        if slowPlan {
            #expect(interim.tokenHistory != nil)
            #expect(store.lastUpdated == nil)
        } else {
            #expect(interim.scanningHistory)
            #expect(interim.weekly.usedPercentage == 30)
        }
        await fetching
        #expect(store.snapshot(for: .codex).tokenHistory?.totals[.quarter]?.total == 123)
        #expect(store.snapshot(for: .codex).weekly.usedPercentage == 30)
        #expect(!store.snapshot(for: .codex).scanningHistory)
    }

    @Test func tokenOnlySuccessDoesNotRefreshPlanAge() async {
        var missing = AgentUsageSnapshot.failure(.claude, message: "Plan limits unavailable")
        missing.tokenHistory = TokenHistory()
        let (store, _, _) = UsageStoreFixtures.makeStore(claude: [missing], codex: [
            UsageStoreFixtures.usage(.codex, fiveHour: 25, weekly: 50)
        ])
        await store.refresh()
        #expect(store.lastUpdated == nil)
        #expect(store.lastSuccess[.claude] == nil)
        #expect(store.refreshLabel == "Some limits unavailable")
    }
}
