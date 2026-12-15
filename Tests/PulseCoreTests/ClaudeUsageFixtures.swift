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
