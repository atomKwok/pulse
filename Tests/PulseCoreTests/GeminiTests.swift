import CryptoKit
import Foundation
import Testing

@testable import PulseCore

@Suite struct GeminiUsageProbeTests {
    private static let samplePayload = """
    {
      "status": "SUCCESS",
      "command": {
        "name": "usage",
        "data": {
          "description": "Within each group, models share a weekly limit and a 5-hour limit.",
          "groups": [
            {
              "name": "Gemini Models",
              "buckets": [
                {
                  "id": "gemini-weekly",
                  "name": "Weekly Limit Remaining",
                  "window": "weekly",
                  "remaining_fraction": 0.79,
                  "reset_time": "2026-12-19T23:06:37Z"
                },
                {
                  "id": "gemini-5h",
                  "name": "Five Hour Limit Remaining",
                  "window": "5h",
                  "remaining_fraction": 0.92,
                  "reset_time": "2026-12-16T15:03:08Z"
                }
              ]
            },
            {
              "name": "Claude and GPT models",
              "buckets": [
                {
                  "id": "3p-weekly",
                  "name": "Weekly Limit Remaining",
                  "window": "weekly",
                  "remaining_fraction": 0.6,
                  "reset_time": null
                },
                {
                  "id": "3p-5h",
                  "name": "Five Hour Limit Remaining",
                  "window": "5h",
                  "remaining_fraction": 1,
                  "reset_time": null
                }
              ]
            }
          ]
        }
      }
    }
    """

    @Test func parsesAgyUsageGroupsAndBuckets() throws {
        let version = ClientVersion("1.5.32")
        let snapshot = GeminiUsageProbe.parseUsageOutput(Self.samplePayload, clientVersion: version)

        #expect(snapshot.agent == .gemini)
        #expect(snapshot.source == .client)
        #expect(snapshot.detail == "Antigravity")
        #expect(snapshot.clientVersion == version)
        #expect(snapshot.issue == nil)
        #expect(abs((snapshot.fiveHour.usedPercentage ?? -1) - 8) < 0.001)
        #expect(abs((snapshot.weekly.usedPercentage ?? -1) - 21) < 0.001)
        #expect(snapshot.fiveHour.resetsAt != nil)
        #expect(snapshot.weekly.resetsAt != nil)

        #expect(snapshot.additional.count == 2)
        #expect(snapshot.additional[0].label == "Claude and GPT models · 5h")
        #expect(snapshot.additional[0].usedPercentage == 0)
        #expect(snapshot.additional[0].resetsAt == nil)
        #expect(snapshot.additional[1].label == "Claude and GPT models · Week")
        #expect(abs((snapshot.additional[1].usedPercentage ?? -1) - 40) < 0.001)
    }

    @Test func clampsOutOfRangeRemainingFractions() {
        #expect(GeminiUsageProbe.usedPercentage(from: 1.5) == 0)
        #expect(GeminiUsageProbe.usedPercentage(from: 1.0) == 0)
        #expect(GeminiUsageProbe.usedPercentage(from: 0.0) == 100)
        #expect(GeminiUsageProbe.usedPercentage(from: -0.25) == 100)
        #expect(GeminiUsageProbe.usedPercentage(from: .nan) == nil)
        #expect(GeminiUsageProbe.usedPercentage(from: nil) == nil)
    }

    @Test func selectsGeminiGroupEvenWhenListedSecond() {
        let payload = """
        {
          "status": "SUCCESS",
          "command": {
            "name": "usage",
            "data": {
              "groups": [
                {
                  "name": "Other models",
                  "buckets": [{ "id": "other-5h", "window": "5h", "remaining_fraction": 0.5 }]
                },
                {
                  "name": "Gemini Models",
                  "buckets": [{ "id": "gemini-5h", "window": "5h", "remaining_fraction": 0.25 }]
                }
              ]
            }
          }
        }
        """
        let snapshot = GeminiUsageProbe.parseUsageOutput(payload)

        #expect(snapshot.fiveHour.usedPercentage == 75)
        #expect(snapshot.weekly.usedPercentage == nil)
        #expect(snapshot.additional.count == 1)
        #expect(snapshot.additional[0].label == "Other models · 5h")
        #expect(snapshot.additional[0].usedPercentage == 50)
    }

    @Test func fetchSucceedsWithInjectedAgyRunner() async {
        let probe = GeminiUsageProbe(
            runCommand: { _, arguments, _, _ in
                if arguments == ["--version"] { return "1.5.32\n" }
                return Self.samplePayload
            },
            findInstallations: { $0 == "agy" ? ["/usr/local/bin/agy"] : [] }
        )

        let snapshot = await probe.fetch(trigger: .automatic)

        #expect(snapshot.clientVersion?.value == "1.5.32")
        #expect(UsageAvailabilityClassifier.status(for: snapshot).availability == .available)
        #expect(SafeDiagnostics.summary(snapshot, activity: .unavailable, success: Date()).contains("Gemini · CLI 1.5.32"))
    }

    @Test func classifiesSignedOutRateLimitTimeoutAndInvalidOutputs() async {
        let signedOut = GeminiUsageProbe.classifiedFailure(
            from: "Error: Please sign in to view account usage. Launch the CLI without arguments to sign in."
        )
        #expect(signedOut.issue == .signedOut)
        #expect(UsageAvailabilityClassifier.status(for: signedOut).availability == .notLoggedIn)

        let rateLimited = GeminiUsageProbe.classifiedFailure(from: "HTTP 429 RESOURCE_EXHAUSTED")
        #expect(rateLimited.issue == .limited)

        let invalid = GeminiUsageProbe.parseUsageOutput("not json at all")
        #expect(invalid.issue == .invalid)

        let empty = GeminiUsageProbe.parseUsageOutput(#"{"status":"SUCCESS","command":{"data":{"groups":[]}}}"#)
        #expect(empty.issue == .noLimits)

        let timeoutProbe = GeminiUsageProbe(
            runCommand: { _, arguments, _, _ in
                if arguments == ["--version"] { return "1.5.32" }
                throw ProcessRunnerError.timedOut("Timed out")
            },
            findInstallations: { $0 == "agy" ? ["/usr/local/bin/agy"] : [] }
        )
        let timedOut = await timeoutProbe.fetch(trigger: .manual)
        #expect(timedOut.issue == .timedOut)
        #expect(timedOut.clientVersion?.value == "1.5.32")
    }

    @Test func missingAgyReportsNotInstalledOrLimitsUnavailableGracefully() async throws {
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-gemini-empty-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let neitherProbe = GeminiUsageProbe(
            findInstallations: { _ in [] },
            locationsProvider: { SessionLocations(home: tempRoot, environment: [:]) }
        )
        let neither = await neitherProbe.fetch(trigger: .automatic)
        #expect(neither.issue == .missing)
        #expect(UsageAvailabilityClassifier.status(for: neither).availability == .notInstalled)

        // Machine with only Gemini CLI installed (no agy) reports limits unavailable cleanly.
        let cliOnlyProbe = GeminiUsageProbe(
            findInstallations: { $0 == "gemini" ? ["/opt/homebrew/bin/gemini"] : [] },
            locationsProvider: { SessionLocations(home: tempRoot, environment: [:]) }
        )
        let cliOnly = await cliOnlyProbe.fetch(trigger: .automatic)
        #expect(cliOnly.issue == .unsupported)
        #expect(UsageAvailabilityClassifier.status(for: cliOnly).availability == .limitsUnavailable)
    }

    @Test func mergerPreservesGeminiReadingOnTimeoutButNotSignOut() {
        let previous = UsageStoreFixtures.usage(.gemini, fiveHour: 14, weekly: 33, detail: "Antigravity")

        let timedOut = UsageSnapshotMerger.merge(
            previous: previous,
            current: .failure(.gemini, message: "Account check timed out."),
            preservedFailureCount: 0
        )
        #expect(timedOut.preservedPrevious)
        #expect(timedOut.snapshot.fiveHour.usedPercentage == 14)

        let signedOut = UsageSnapshotMerger.merge(
            previous: previous,
            current: .failure(.gemini, message: "Sign in to Gemini to see plan limits."),
            preservedFailureCount: 0
        )
        #expect(!signedOut.preservedPrevious)
        #expect(signedOut.snapshot.windows.isEmpty)
    }
}

@Suite struct GeminiSessionAndTokenTests {
    @Test func locationsHonorGeminiCLIHomeEnvironment() {
        let home = URL(fileURLWithPath: "/Users/example", isDirectory: true)
        let defaultLocations = SessionLocations(home: home, environment: [:])
        #expect(defaultLocations.gemini.path == "/Users/example/.gemini")

        let customParent = SessionLocations(home: home, environment: ["GEMINI_CLI_HOME": "/tmp/custom-home"])
        #expect(customParent.gemini.path == "/tmp/custom-home/.gemini")

        let customExplicit = SessionLocations(home: home, environment: ["GEMINI_CLI_HOME": "/tmp/custom/.gemini"])
        #expect(customExplicit.gemini.path == "/tmp/custom/.gemini")

        let relativeIgnored = SessionLocations(home: home, environment: ["GEMINI_CLI_HOME": "relative/path"])
        #expect(relativeIgnored.gemini.path == "/Users/example/.gemini")
    }

    @Test func unreadableGeminiTmpMarksAgentUnavailableWithoutCrashing() async throws {
        let tempHome = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-gemini-unavail-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempHome, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempHome) }

        let monitor = SessionMonitor(locations: SessionLocations(home: tempHome, environment: [:]))
        let sessions = await monitor.gemini()
        let health = await monitor.health(for: [.gemini])

        #expect(sessions.isEmpty)
        #expect(health[.gemini] == .unavailable)
    }

    @Test func monitorsGeminiCLISessionsAndResolvesProjects() async throws {
        let tempHome = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-gemini-sessions-\(UUID().uuidString)")
        let geminiRoot = tempHome.appendingPathComponent(".gemini")
        let projectPath = "/Users/dev/workspaces/aurora"
        let hash = SHA256.hash(data: Data(projectPath.utf8)).map { String(format: "%02x", $0) }.joined()

        let hashedChats = geminiRoot.appendingPathComponent("tmp/\(hash)/chats")
        let rootFileChats = geminiRoot.appendingPathComponent("tmp/project-b/chats")
        try FileManager.default.createDirectory(at: hashedChats, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: rootFileChats, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempHome) }

        // Map hashed project via projects.json and second project via .project_root.
        let projectsJSON = """
        { "projects": { "\(projectPath)": "aurora-slug" } }
        """
        try projectsJSON.write(to: geminiRoot.appendingPathComponent("projects.json"), atomically: true, encoding: .utf8)
        try "/Users/dev/workspaces/nebula\n".write(
            to: geminiRoot.appendingPathComponent("tmp/project-b/.project_root"),
            atomically: true,
            encoding: .utf8
        )

        let now = Date()
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let recentStamp = formatter.string(from: now.addingTimeInterval(-10))
        let olderStamp = formatter.string(from: now.addingTimeInterval(-400))

        // Session 1 (JSON): awaiting tool approval -> waiting
        let waitingSession = """
        {
          "sessionId": "gem-waiting",
          "startTime": "\(recentStamp)",
          "lastUpdated": "\(recentStamp)",
          "summary": "Refactor parser",
          "messages": [
            {
              "id": "m1",
              "timestamp": "\(recentStamp)",
              "type": "gemini",
              "model": "gemini-2.5-pro",
              "toolCalls": [{ "status": "awaiting_approval" }]
            }
          ]
        }
        """
        try waitingSession.write(
            to: hashedChats.appendingPathComponent("session-2026-12-16-001.json"),
            atomically: true,
            encoding: .utf8
        )

        // Session 2 (JSONL): completed response -> idle
        let idleSession = """
        {"sessionId":"gem-idle","startTime":"\(olderStamp)","lastUpdated":"\(olderStamp)","summary":"Add docs"}
        {"id":"m1","timestamp":"\(olderStamp)","type":"user"}
        {"id":"m2","timestamp":"\(olderStamp)","type":"gemini","model":"gemini-2.5-flash","tokens":{"input":500,"output":120,"cached":200,"thoughts":30,"tool":10,"total":660}}
        """
        try idleSession.write(
            to: rootFileChats.appendingPathComponent("session-2026-12-16-002.jsonl"),
            atomically: true,
            encoding: .utf8
        )

        let monitor = SessionMonitor(locations: SessionLocations(home: tempHome, environment: [:]))
        let sessions = await monitor.gemini(now: now)
        let health = await monitor.health(for: [.gemini])

        #expect(health[.gemini] == .logs)
        #expect(sessions.count == 2)

        let waiting = try #require(sessions.first { $0.id == "gem-waiting" })
        #expect(waiting.agent == .gemini)
        #expect(waiting.cli)
        #expect(waiting.project == "aurora")
        #expect(waiting.state == .waiting)
        #expect(waiting.rowLabel == "aurora · CLI · Refactor parser")

        let idle = try #require(sessions.first { $0.id == "gem-idle" })
        #expect(idle.project == "nebula")
        #expect(idle.state == .idle)
        #expect(idle.rowLabel == "nebula · CLI · Add docs")
    }

    @Test func readsGeminiTokenHistoryWithoutDoubleCountingCacheAndIncludesThoughts() async throws {
        let tempHome = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-gemini-tokens-\(UUID().uuidString)")
        let geminiRoot = tempHome.appendingPathComponent(".gemini")
        let chats = geminiRoot.appendingPathComponent("tmp/pulse-repo/chats")
        try FileManager.default.createDirectory(at: chats, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempHome) }

        let now = Date()
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let stamp = formatter.string(from: now.addingTimeInterval(-30))

        // input=12000 includes cached=8000 -> uncached=4000, tool=50 -> input=4050, cacheRead=8000,
        // output=450 + thoughts=300 -> output=750, total=12800.
        let sessionJSON = """
        {
          "sessionId": "tok-1",
          "startTime": "\(stamp)",
          "lastUpdated": "\(stamp)",
          "messages": [
            {
              "id": "r1",
              "timestamp": "\(stamp)",
              "type": "gemini",
              "model": "gemini-4-neon",
              "tokens": {
                "input": 12000,
                "output": 450,
                "cached": 8000,
                "thoughts": 300,
                "tool": 50,
                "total": 12800
              }
            }
          ]
        }
        """
        let sessionFile = chats.appendingPathComponent("session-2026-12-16-tok.json")
        try sessionJSON.write(to: sessionFile, atomically: true, encoding: .utf8)

        let reader = GeminiTokenReader()
        let history = try #require(await reader.history(in: geminiRoot, now: now))
        let today = try #require(history.totals[.today])

        #expect(today.input == 4050)
        #expect(today.cacheRead == 8000)
        #expect(today.output == 750)
        #expect(today.total == 12800)
        #expect(today.pricedTokens == 12800)
        // Expected cost at gemini-4-neon ($3/M input, $15/M output, $0.15/M cache read):
        // (4050 * 3 + 8000 * 0.15 + 750 * 15) * 1000 = (12150 + 1200 + 11250) * 1000 = 24_600_000 nanoUSD
        #expect(today.nanoUSD == 24_600_000)

        let report = TokenReport(histories: [.gemini: history], period: .today, metric: .tokens, now: now)
        #expect(report.total.gemini.total == 12800)
        #expect(report.total.total.total == 12800)
        #expect(report.models["Gemini 4 Neon"]?.gemini.total == 12800)
        #expect(report.projects["pulse-repo"]?.gemini.total == 12800)
    }

    @Test func pricesGeminiModelsWithLongContextThresholdsAndFormatsNames() {
        let standardPro = LocalTokenUsage(input: 200_000, output: 1_000).priced(model: "gemini-2.5-pro-preview-06-05")
        let longPro = LocalTokenUsage(input: 200_001, output: 1_000).priced(model: "gemini-2.5-pro")
        #expect(standardPro.nanoUSD == 260_000_000)
        #expect(longPro.nanoUSD == 515_002_500)

        let flash = LocalTokenUsage(input: 1_000, output: 1_000, cacheRead: 1_000).priced(model: "gemini-3.8-flash")
        #expect(flash.nanoUSD == 4_575_000)

        #expect(LocalTokenUsage(input: 100).priced(model: "gemini-unknown-99").apiValue == nil)
        #expect(LocalTokenUsage(input: 1_000, output: 1_000, cacheRead: 1_000).priced(model: "gemini-4-neon-high").nanoUSD == 18_150_000)
        #expect(TokenHistory.displayModel("gemini-4-neon") == "Gemini 4 Neon")
        #expect(TokenHistory.displayModel("gemini-4-neon-high") == "Gemini 4 Neon")
        #expect(TokenHistory.displayModel("gemini-2.5-pro") == "Gemini 2.5 Pro")
        #expect(TokenHistory.displayModel("gemini-3.8-flash") == "Gemini 3.8 Flash")
    }

    @Test func monitorsAntigravityTranscriptsAndReadsTokenHistory() async throws {
        let tempHome = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-agy-sessions-\(UUID().uuidString)")
        let agyRoot = tempHome.appendingPathComponent(".gemini/antigravity-cli")
        let convDir = agyRoot.appendingPathComponent("brain/conv-123/.system_generated/logs")
        try FileManager.default.createDirectory(at: convDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempHome) }

        let now = Date()
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let stamp = formatter.string(from: now.addingTimeInterval(-10))

        let transcript = """
        {"type":"USER_INPUT","status":"DONE","created_at":"\(stamp)","step_index":1}
        {"type":"PLANNER_RESPONSE","status":"DONE","created_at":"\(stamp)","step_index":2,"model":"gemini-4-neon-high","input_tokens":2000,"output_tokens":500,"cache_read_tokens":10000,"tool_calls":[{"name":"run_command"}]}
        """
        try transcript.write(to: convDir.appendingPathComponent("transcript.jsonl"), atomically: true, encoding: .utf8)

        let locations = SessionLocations(home: tempHome, environment: [:])
        let monitor = SessionMonitor(locations: locations)
        let sessions = await monitor.gemini(now: now)
        let health = await monitor.health(for: [.gemini])

        #expect(health[.gemini] == .logs)
        #expect(sessions.count == 1)
        let active = try #require(sessions.first)
        #expect(active.id == "conv-123")
        #expect(active.agent == .gemini)
        #expect(active.state == .working)

        let reader = GeminiTokenReader()
        let history = try #require(await reader.history(in: locations.gemini, antigravityRoots: locations.antigravityRoots, now: now))
        let today = try #require(history.totals[.today])
        #expect(today.input == 2000)
        #expect(today.output == 500)
        #expect(today.cacheRead == 10000)
        #expect(today.total == 12500)
        #expect(today.pricedTokens == 12500)
        // (2000*3 + 10000*0.15 + 500*15) * 1000 = (6000 + 1500 + 7500) * 1000 = 15_000_000
        #expect(today.nanoUSD == 15_000_000)
    }

    @Test func antigravityStateTransitionsCoverWaitingIdleAndWorkspaceParsing() {
        #expect(AntigravitySessionParser.primaryProject(
            fromWorkspaceURIs: #"["file:///Users/dev/Library/Application%20Support/orca/chat-scratch/abc","file:///Users/dev/work/pulse-gemini"]"#
        ) == "pulse-gemini")

        let waitingTail = AntigravitySessionParser.TailMetadata(
            type: "PLANNER_RESPONSE", status: "DONE", date: Date(), stepIndex: 3, toolNames: ["ask_question"]
        )
        #expect(AntigravitySessionParser.deriveState(tail: waitingTail, summary: nil, age: 10) == .waiting)

        let doneTail = AntigravitySessionParser.TailMetadata(
            type: "PLANNER_RESPONSE", status: "DONE", date: Date(), stepIndex: 4, toolNames: []
        )
        #expect(AntigravitySessionParser.deriveState(tail: doneTail, summary: nil, age: 10) == .idle)

        let staleWorking = AntigravitySessionParser.TailMetadata(
            type: "GENERIC", status: "DONE", date: Date(), stepIndex: 5, toolNames: []
        )
        #expect(AntigravitySessionParser.deriveState(tail: staleWorking, summary: nil, age: 300) == .idle)
    }
}
