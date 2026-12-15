import Testing

@testable import PulseCore

@Suite struct ClaudeUsageDecodingTests {
    @Test func decodesBothWindows() {
        #expect(ClaudeUsageFixtures.fiveHourUtilization(ClaudeUsageFixtures.usageJSON) == 42.5)
        #expect(ClaudeUsageFixtures.weeklyUtilization(ClaudeUsageFixtures.usageJSON) == 67.0)
    }

    @Test func toleratesMissingWeeklyWindow() {
        #expect(ClaudeUsageFixtures.fiveHourUtilization(ClaudeUsageFixtures.fiveHourOnlyJSON) == 10.0)
        #expect(ClaudeUsageFixtures.weeklyIsMissing(ClaudeUsageFixtures.fiveHourOnlyJSON))
    }

    @Test func parsesISODatesWithAndWithoutFractionalSeconds() {
        #expect(ClaudeUsageFixtures.parsesISODate("2026-01-01T10:00:00.000Z"))
        #expect(ClaudeUsageFixtures.parsesISODate("2026-01-01T10:00:00Z"))
        #expect(!ClaudeUsageFixtures.parsesISODate("not-a-date"))
    }

    @Test func parsesMicrosecondPrecisionOffsetsFromLiveAPI() {
        // Shape observed from the live usage endpoint.
        #expect(ClaudeUsageFixtures.parsesISODate("2026-07-08T08:00:00.348861+00:00"))
        #expect(ClaudeUsageFixtures.isoDatesParseToSameInstant(
            "2026-01-01T10:00:00.500000Z",
            "2026-01-01T10:00:00.500Z"
        ))
    }
}

@Suite struct ClaudeClientTests {
    @Test func clientResponseContainsReportedLimitsOnly() {
        let response = #"{"type":"control_response","response":{"request_id":"limits","subtype":"success","response":{"rate_limits_available":true,"rate_limits":{"seven_day":{"utilization":33}}}}}"#
        let snapshot = ClaudeAccountUsage.clientReading(response, plan: "Pro")
        #expect(snapshot?.weekly.usedPercentage == 33)
        #expect(snapshot?.fiveHour.usedPercentage == nil)
        #expect(snapshot?.source == .client)
        #expect(snapshot?.detail == "Pro")
    }

    @Test func onlyReportSignedOutWhenConfirmed() {
        let response = #"{"type":"control_response","response":{"request_id":"init","response":{"account":{"tokenSource":"none"}}}}"#
        #expect(ClaudeAccountUsage.clientSignedOut(response))
        #expect(!ClaudeAccountUsage.clientSignedOut("unavailable"))
        guard let snapshot = ClaudeAccountUsage.clientReading(response, plan: nil) else {
            Issue.record("A confirmed sign-out must stop history fallback")
            return
        }
        #expect(UsageAvailabilityClassifier.status(for: snapshot).availability == .notLoggedIn)
    }

    @Test func retryOnlyForUnsupportedUsageRequests() {
        let error = #"{"type":"control_response","response":{"request_id":"limits","subtype":"error","error":"Unsupported control request subtype: get_usage"}}"#
        #expect(ClaudeAccountUsage.unsupportedUsage(error))
        #expect(!ClaudeAccountUsage.unsupportedUsage(#"{"type":"control_response","response":{"request_id":"limits","subtype":"error","error":"Authentication failed"}}"#))
        let signedOut = #"{"type":"control_response","response":{"request_id":"init","response":{"account":{"tokenSource":"none"}}}}"#
        #expect(ClaudeAccountUsage.clientReading(signedOut + "\n" + error, plan: nil)?.windows.isEmpty == true)
    }

    @Test func missingOrUnsupportedClientReturnsNoQuotas() {
        #expect(ClaudeAccountUsage.clientReading("", plan: nil) == nil)
        let response = #"{"type":"control_response","response":{"request_id":"limits","subtype":"error","error":"unsupported"}}"#
        #expect(ClaudeAccountUsage.clientReading(response, plan: nil) == nil)
    }
}

@Suite struct ClientDiscoveryTests {
    @Test func unsupportedClientFallsThroughOnce() async throws {
        let (count, snapshot) = try await ClaudeUsageFixtures.competingClients(signedOut: false)
        #expect(count == 2)
        #expect(snapshot.weekly.usedPercentage == 12)
        #expect(snapshot.clientVersion?.value == "2.4.6")
        #expect(snapshot.issue == nil)
    }

    @Test func signOutStopsClientDiscovery() async throws {
        let (_, snapshot) = try await ClaudeUsageFixtures.competingClients(signedOut: true)
        #expect(snapshot.windows.isEmpty)
        #expect(snapshot.issue == .signedOut)
    }

    @Test func diagnosticsOnlyExposeVersionAndKnownFailure() {
        var snapshot = AgentUsageSnapshot.failure(.codex, message: "sensitive account data")
        snapshot.issue = .timedOut
        snapshot.clientVersion = ClientVersion("client/1.2.3 (private path)")
        let report = SafeDiagnostics.summary(snapshot, activity: .logs, success: nil)
        #expect(report.contains("1.2.3"))
        #expect(report.contains("timed out"))
        #expect(!report.contains("private"))
        #expect(!report.contains("sensitive"))
    }
}
