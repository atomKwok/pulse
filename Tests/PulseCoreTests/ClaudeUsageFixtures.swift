import Foundation

@testable import PulseCore

final class CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    /// Returns the call number (1-based) after incrementing.
    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }
}

enum ClaudeUsageFixtures {
    static let usageJSON = """
    {
      "five_hour": { "utilization": 42.5, "resets_at": "2026-01-01T10:00:00.000Z" },
      "seven_day": { "utilization": 67.0, "resets_at": "2026-01-05T00:00:00Z" }
    }
    """

    static let fiveHourOnlyJSON = """
    {
      "five_hour": { "utilization": 10.0, "resets_at": "2026-01-01T10:00:00Z" }
    }
    """

    static func decodedUsage(_ json: String) -> ClaudeUsageResponse? {
        try? JSONDecoder().decode(ClaudeUsageResponse.self, from: Data(json.utf8))
    }

    static func fiveHourUtilization(_ json: String) -> Double? {
        decodedUsage(json)?.fiveHour?.utilization
    }

    static func weeklyUtilization(_ json: String) -> Double? {
        decodedUsage(json)?.sevenDay?.utilization
    }

    static func weeklyIsMissing(_ json: String) -> Bool {
        guard let decoded = decodedUsage(json) else {
            return false
        }
        return decoded.sevenDay == nil
    }

    static func parsesISODate(_ value: String) -> Bool {
        UsageTimestamp.parseISODate(value) != nil
    }

    static func isoDatesParseToSameInstant(_ lhs: String, _ rhs: String) -> Bool {
        guard
            let left = UsageTimestamp.parseISODate(lhs),
            let right = UsageTimestamp.parseISODate(rhs)
        else {
            return false
        }
        return abs(left.timeIntervalSince(right)) < 0.002
    }
}

extension ClaudeUsageFixtures {
    // Exercise executable discovery, stdin, response parsing and fallback
    // without consulting an installed client or account.
    static func competingClients(signedOut: Bool) async throws -> (Int, AgentUsageSnapshot) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let dirs = ["older", "alias", "current"].map { root.appendingPathComponent($0) }
        for dir in dirs { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        let executables = dirs.map { $0.appendingPathComponent("client") }
        let initReply = signedOut
            ? #"{"type":"control_response","response":{"request_id":"init","response":{"account":{"tokenSource":"none"}}}}"#
            : #"{"type":"control_response","response":{"request_id":"init","response":{"claude_code_version":"1.0.0"}}}"#
        let unsupported = #"{"type":"control_response","response":{"request_id":"limits","subtype":"error","error":"Unsupported control request subtype: get_usage"}}"#
        let current = """
        {"type":"control_response","response":{"request_id":"init","response":{"claude_code_version":"2.4.6"}}}
        {"type":"control_response","response":{"request_id":"limits","subtype":"success","response":{"rate_limits_available":true,"rate_limits":{"seven_day":{"utilization":12}}}}}
        """
        for (file, reply) in [(executables[0], initReply + "\n" + unsupported), (executables[2], current)] {
            let script = "#!/bin/sh\ncat >/dev/null\ncat <<'REPLY'\n" + reply + "\nREPLY\n"
            try Data(script.utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        }
        try FileManager.default.createSymbolicLink(at: executables[1], withDestinationURL: executables[0])
        let candidates = ProcessRunner.installations("client", directories: dirs.map(\.path))
        return (candidates.count, await ClaudeAccountUsage.cli(plan: nil, candidates: candidates))
    }
}
