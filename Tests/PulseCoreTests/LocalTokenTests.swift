import Testing
@testable import PulseCore

@Suite struct LocalTokenTests {
    @Test func mergesRepliesAndHandlesIncompleteLines() async throws {
        let samples = try await LocalTokenFixtures.samples()
        #expect(samples.map { $0?.total } == [nil, 105, 105, 214, 217, 217, nil, 105, 320])
        #expect(samples[1]?.cacheRead == 80)
    }

    @Test func localTotalsDoNotInventLimits() {
        var snapshot = AgentUsageSnapshot.failure(.claude, message: "Plan limits unavailable")
        snapshot.tokenHistory = TokenHistory(totals: [.week: LocalTokenUsage(input: 100, output: 300)])
        snapshot.source = .localTokens
        #expect(snapshot.windows.isEmpty)
        #expect(UsageAvailabilityClassifier.status(for: snapshot).availability == .limitsUnavailable)
        #expect(SafeDiagnostics.summary(snapshot, activity: .metadata, success: nil).contains("Local token logs"))
    }

    @Test func desktopUsesNewestMatchingSample() {
        let reading = LocalTokenFixtures.historyForActiveOrganization()
        #expect(reading?.weekly.usedPercentage == 30)
        #expect(reading?.source == .desktop)
        #expect(LocalTokenFixtures.historyForActiveOrganization(nil) == nil)
        #expect(LocalTokenFixtures.historyForActiveOrganization(" ") == nil)
        #expect(LocalTokenFixtures.historyForActiveOrganization("different") == nil)
    }
}

@Suite struct TokenPeriodTests {
    @Test func formatSwitchPreservesEarlierIncrements() async throws {
        let totals = try await LocalTokenFixtures.mixedHistory()
        #expect(totals == [100, 120, 120])
    }

    @Test func avoidsDuplicateRunningTotalsAndIncludedSubcounts() async throws {
        let history = try #require(try await LocalTokenFixtures.rolloutHistory())
        #expect(history.totals[.today]?.total == 180)
        #expect(history.totals[.yesterday]?.total == 120)
        #expect(history.totals[.yesterday]?.cacheRead == 80)
        #expect(history.totals[.week]?.total == 420)
        #expect(history.totals[.month]?.total == 660)
    }

    @Test func planCacheKeepsLatestTokenReading() {
        let previous = UsageStoreFixtures.usage(.codex, fiveHour: 34, weekly: 45)
        var current = AgentUsageSnapshot.failure(.codex, message: "Rate limit reached")
        current.tokenHistory = TokenHistory(totals: [.today: LocalTokenUsage(output: 18)])
        let merged = UsageSnapshotMerger.merge(previous: previous, current: current, preservedFailureCount: 0)
        #expect(merged.preservedPrevious)
        #expect(merged.snapshot.tokenHistory?.totals[.today]?.total == 18)
    }
}

@Suite struct TokenPricingTests {
    @Test func distinguishesCacheRetentionAndUnknownRates() {
        let tokens = LocalTokenUsage(input: 1000, output: 100, cacheWrite: 500, cacheRead: 500)
        let priced = tokens.priced(model: "claude-opus-5", longWrites: 200)
        #expect(priced.nanoUSD == 11_625_000)
        #expect(priced.pricedTokens == tokens.total)
        #expect(tokens.priced(model: "unknown").apiValue == nil)
        #expect(LocalTokenUsage().apiValue == 0)
    }

    @Test func usesPerRequestThresholds() {
        let short = LocalTokenUsage(input: 272_000).priced(model: "gpt-6.3-astra")
        let long = LocalTokenUsage(input: 272_001).priced(model: "gpt-6.3-astra")
        #expect(short.nanoUSD == 2_176_000_000)
        #expect(long.nanoUSD == 4_352_016_000)
    }

    @Test func turnContextAndDuplicateResponses() async throws {
        let history = try #require(try await LocalTokenFixtures.rolloutHistory())
        let today = try #require(history.totals[.today])
        #expect(today.apiValueLabel.contains("priced tokens only"))
        #expect(today.apiValueHelp.contains("60 tokens"))
        #expect(today.pricedTokens == 120)
        #expect(today.total == 180)
        #expect(today.nanoUSD == 250_500)
        #expect(history.totals[.week]?.nanoUSD == 751_500)
    }
}

@Suite struct TokenReportTests {
    @Test func alignsSnapshotsAcrossMidnight() {
        let today = LocalTokenFixtures.midnightReport(.today)
        #expect(today.total.total.total == 20)
        #expect(today.projects["Old"] == nil)
        #expect(today.trend[23].total.total == 0)
        let yesterday = LocalTokenFixtures.midnightReport(.yesterday)
        #expect(yesterday.trend[23].total.total == 100)
        #expect(yesterday.models["Earlier"]?.total.total == 100)
        let week = LocalTokenFixtures.midnightReport(.week)
        #expect(week.total.total.total == 120)
        #expect(week.projects["Outside"] == nil)
        #expect(week.busiest == 1)
    }

    @Test func filtersPeriodsAndCombinesFoldersWithCachedTokens() {
        var a = TokenHistory(), b = TokenHistory()
        a.include(.init(cacheRead: 20), daysAgo: 0, hour: 12, model: "claude-opus-5-5", project: "Repo")
        a.include(.init(output: 4), daysAgo: 89, project: "Other")
        a.include(.init(output: 100), daysAgo: 90, project: "Outside")
        b.include(.init(input: 80), daysAgo: 0, hour: 13, model: "gpt-6.3-astra", project: "Repo")
        b.include(.init(input: 600), daysAgo: 1, project: "Other")
        b.include(.init(input: 9), daysAgo: 4, project: "Other")
        let both = TokenReport(histories: [.claude: a, .codex: b], period: .week, metric: .tokens)
        #expect(both.trend.count == 7)
        #expect(both.trend.last?.total.cacheRead == 20)
        #expect(both.total.total.total == 709)
        #expect(both.projects["Repo"]?.total.total == 100)
        #expect(both.top(both.projects).first?.key == "Other")
        #expect(both.models["Opus 5.5"]?.claude.total == 20)
        #expect(both.models["GPT-6.3 Astra"]?.codex.total == 80)
        #expect(both.activeDays == 3)
        #expect(both.busiest == 1)
        let one = TokenReport(histories: [.claude: a], period: .today, metric: .tokens)
        #expect(one.trend.count == 24)
        #expect(one.trend[12].total.total == 20)
        #expect(one.total.codex.total == 0)
        #expect(TokenPeriod.quarter.ages == 0..<90)
        #expect(a.totals[.quarter]?.total == 24)
    }
}

@Suite struct CompressedHistoryTests {
    @Test func readsOlderFramesAndRejectsTruncation() async throws {
        let scans = try await LocalTokenFixtures.archiveChecks()
        #expect(scans.map { $0?.totals[.quarter]?.total } == [1000, 1000, 1000, nil, 1000])
        #expect(scans[0]?.totals[.month] == nil)
        #expect(scans[0]?.totals[.quarter]?.pricedTokens == 1000)
        #expect(scans[3]?.incomplete == true)
        #expect(scans[4]?.incomplete == false)
    }
}
