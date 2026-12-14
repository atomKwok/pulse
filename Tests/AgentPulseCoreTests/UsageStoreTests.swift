import Testing

@testable import AgentPulseCore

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
