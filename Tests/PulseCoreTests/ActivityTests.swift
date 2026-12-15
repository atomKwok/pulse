import Testing
@testable import PulseCore

@Suite struct ActivityTests {
    @Test func cliMetadata() throws {
        let session = try ActivityFixtures.claude("busy")
        #expect(session.cli)
        #expect(session.project == "project")
        #expect(session.rowLabel == "project · CLI · Review")
        #expect(session.state == .working)
        #expect(try ActivityFixtures.claude("waiting").state == .waiting)
        #expect(try ActivityFixtures.claude("idle").state == .idle)
    }

    @Test func sessionNamesPreferDistinctProjectNames() throws {
        let rows = try #require(try ActivityFixtures.indexed(named: true))
        #expect(rows.first { !$0.cli }?.rowLabel == "Repo · Desktop · Snowcap")
        #expect(rows.first { $0.cli }?.rowLabel == "one · CLI · Review")
        let unnamed = Session(id: "a", agent: .claude, project: "Repo", cli: false, state: .idle, projectName: "repo")
        #expect(unnamed.rowLabel == "Repo · Desktop")
    }

    @Test func customDirectoriesAreIndependent() async {
        let paths = SessionLocations(environment: ["CLAUDE_CONFIG_DIR": "/tmp/profile", "CODEX_HOME": "/tmp/second"])
        let monitor = SessionMonitor(locations: paths)
        #expect(await monitor.watchedPaths(for: [.claude]) == ["/tmp/profile/sessions"])
        #expect(paths.codex.path == "/tmp/second")
    }

    @Test func newChatUsesWorkspaceRootBeforeFirstTurn() throws {
        let rows = try #require(try ActivityFixtures.indexed(named: true, newChats: true))
        let chat = try #require(rows.first { $0.id == "new" })
        #expect(chat.turn == nil)
        #expect(chat.state == .idle)
        #expect(chat.rowLabel == "Repo · Desktop · Snowcap")
        #expect(!rows.contains { $0.id == "old" || $0.id == "archived" })
        #expect(ActivityNotice.changes(from: nil, to: chat).isEmpty)
    }

    @MainActor @Test func newChatsSortFirstWithinActivityGroup() {
        let store = AgentStatusStore()
        for agent in AgentKind.allCases {
            let rows = [
                Session(id: "a", agent: agent, project: "Alpha", cli: false, state: .idle, lastActivity: 15),
                Session(id: "z", agent: agent, project: "Zeta", cli: false, state: .idle, lastActivity: 20),
                Session(id: "b", agent: agent, project: "Busy", cli: true, state: .working, lastActivity: 10)
            ]
            store.update(agent, sessions: rows) { _, _ in }
            #expect(store.snapshots[agent]?.sessions.map(\.id) == ["b", "z", "a"])
        }
    }

    @Test func panelOpenBypassesUnchangedIndexStamp() async throws {
        #expect(try await ActivityFixtures.forcedScan())
    }

    @Test func latestTurnWins() throws {
        let rows = try #require(try ActivityFixtures.indexed())
        #expect(rows.count == 2)
        #expect(rows.first { $0.cli }?.turn == "b")
        #expect(rows.first { !$0.cli }?.interrupted == true)
    }

    @Test(arguments: [false, true])
    func resumedTurnWithStaleHistory(longTurn: Bool) async throws {
        let (initial, watched, resumed, finished) = try await ActivityFixtures.resumedTurn(longTurn: longTurn)
        #expect(initial?.state == .idle)
        #expect(watched)
        let chat = try #require(resumed)
        #expect(chat.state == .working)
        #expect(chat.turn == "next")
        #expect(chat.displayName == "Snowcap")
        let end = try #require(finished)
        #expect(end.state == .idle)
        #expect(end.turn == "next")
        #expect(!end.interrupted)
    }

    @Test(arguments: ["task_complete", "turn_aborted", "turn_failed"])
    func terminalLogEndsIndexedTurn(_ type: String) throws {
        let row = try #require(try ActivityFixtures.terminalEvent(type))
        #expect(row.state == .idle)
        #expect(row.interrupted == (type != "task_complete"))
    }

    @Test(arguments: [true, false])
    func fallbackUsesLatestTurn(newestFirst: Bool) async throws {
        let rows = try #require(try await ActivityFixtures.duplicateLogs(newestFirst: newestFirst))
        #expect(rows.count == 1)
        #expect(rows.first?.state == .working)
        #expect(rows.first?.turn == "1")
    }

    @Test func fallbackRecoversLatestThreadName() async throws {
        let labels = try await ActivityFixtures.fallbackLabels()
        #expect(labels == ["Repo · Desktop", "Repo · Desktop · Build dashboard"])
    }

    @Test func truncatedLog() throws {
        #expect(try ActivityFixtures.tail("task_started")?.state == .working)
        #expect(try ActivityFixtures.tail("task_complete")?.state == .idle)
        #expect(try ActivityFixtures.tail("turn_aborted")?.interrupted == true)
        #expect(try ActivityFixtures.tail("request_user_input")?.state == .waiting)
    }

    @MainActor @Test func concurrentSessions() {
        let store = AgentStatusStore()
        var notices: [ActivityNotice] = []
        var a = Session(id: "a", agent: .claude, project: "a", cli: true, state: .working)
        var b = Session(id: "b", agent: .claude, project: "b", cli: false, state: .idle)
        func send() {
            store.update(.claude, sessions: [a, b]) { _, event in notices.append(event) }
        }
        send()
        #expect(notices.isEmpty)
        b.state = .working
        send()
        send()
        a.state = .idle
        send()
        #expect(store.snapshots[.claude]?.state == .working)
        b.state = .waiting
        send()
        #expect(store.snapshots[.claude]?.state == .waiting)
        b.state = .working
        send()
        b.state = .idle
        b.interrupted = true
        send()
        #expect(notices == [.started, .finished, .attention])
    }

    @Test func desktopFreshness() {
        #expect(ActivityFixtures.history(age: 5)?.windows.map(\.kind) == [.weekly])
        #expect(ActivityFixtures.history(age: 2000) == nil)
    }

    @Test func onlyReportedWindows() throws {
        let usage = try #require(ClaudeUsageFixtures.decodedUsage(
            #"{"five_hour":null,"seven_day":{"utilization":0},"seven_day_opus":{"utilization":55}}"#))
        let snapshot = usage.snapshot(plan: "Max")
        #expect(snapshot.windows.map(\.kind) == [.weekly, .opus])
        #expect(snapshot.windows.first?.usedPercentage == 0)
    }

    @Test func accountLimits() throws {
        let limits = try CodexUsageProbe().decodeLimits(["rateLimitsByLimitId": [
            "codex": ["individualLimit": ["remainingPercent": 63]],
            "other": ["primary": ["usedPercent": 9, "windowDurationMins": 300]]
        ]], plan: "business")
        #expect(limits.fiveHour == nil)
        #expect(limits.extras.map(\.usedPercentage) == [37, 9])
    }

    @Test func checkLocalIndexWhenRequested() async {
        #expect(await ActivityFixtures.live())
    }
}

@Suite struct PanelRenderingTests {
    @MainActor @Test func sessionRowsReturnToTheirOriginalHeight() {
        #expect(ActivityFixtures.stableDisclosureHeights())
    }

    @MainActor @Test func compactPanel() async throws {
        #expect(try await ActivityFixtures.render())
    }

    @Test func cachedLimits() {
        let result = CodexUsageProbe().logLimits(["primary": ["window_minutes": 10080, "used_percent": 71]])
        #expect(result?.weekly?.usedPercent == 71)
        #expect(result?.fiveHour == nil)
        #expect(CodexUsageProbe().logLimits(["primary": ["used_percent": 44, "resets_at": 12]]) == nil)
    }
}

@Suite struct RecoveryTests {
    @Test func writerDisappearanceHasGracePeriod() async throws {
        #expect(try await ActivityFixtures.checkWriterRecovery())
    }

    @MainActor @Test func sleepAndWakeRestorePollingState() {
        let (usage, _, _) = UsageStoreFixtures.makeStore(claude: [], codex: [])
        usage.setSleeping(true)
        #expect(usage.sleeping)
        usage.setSleeping(false)
        #expect(!usage.sleeping)
    }
}

@Suite struct RolloutTests {
    @Test func handlesAppendsPartialRecordsAndReplacement() throws {
        #expect(try ActivityFixtures.incrementalReads())
    }
}

@Suite struct DisplayTests {
    @Test func pinnedPanelFollowsItsOwnScreen() {
        #expect(ActivityFixtures.displayChecks())
    }
}

@Suite struct ActivityReliabilityTests {
    @Test func newLogsDoNotWaitForIndexOrReviveArchivedThreads() async throws {
        let rows = try await ActivityFixtures.unindexedTurn()
        #expect(rows.first { $0.id == "unindexed" }?.state == .working)
        #expect(rows.filter { $0.id == "two" }.count == 1)
        #expect(rows.first { $0.id == "two" }?.state == .idle)
        #expect(!rows.contains { $0.id == "archived" })
    }

    @Test func catalogNamesSurviveLockedHistory() async throws {
        let (label, state, restored) = try await ActivityFixtures.lockedHistory()
        #expect(label == "Snowcap")
        #expect(state == .working)
        #expect(restored)
    }

    @MainActor @Test func unreadableSourcesDoNotImplyIdleOrReplayAlerts() throws {
        let store = AgentStatusStore()
        let working = try ActivityFixtures.claude("working")
        #expect(store.snapshots[.claude]?.state == .unknown)
        store.update(.claude, sessions: [working]) { _, _ in Issue.record("Startup alert") }
        store.update(.claude, sessions: [], available: false) { _, _ in Issue.record("Outage alert") }
        #expect(store.snapshots[.claude]?.state == .unknown)
        store.update(.claude, sessions: [working]) { _, _ in Issue.record("Replayed work") }
        #expect(store.snapshots[.claude]?.state == .working)
        store.update(.claude, sessions: []) { _, _ in }
        #expect(store.snapshots[.claude]?.state == .idle)
        #expect(try ActivityFixtures.claude("future-status").state == .unknown)
        #expect(AgentState.aggregate([.idle, .unknown]) == .unknown)
        #expect(AgentState.aggregate([.unknown, .working]) == .working)
    }
}
