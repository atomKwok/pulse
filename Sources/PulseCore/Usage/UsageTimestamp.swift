import Foundation

enum UsageTimestamp {
    static func parseISODate(_ isoString: String?) -> Date? {
        guard let isoString else {
            return nil
        }

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: isoString) {
            return date
        }

        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: isoString) {
            return date
        }

        // The usage endpoint returns microsecond-precision fractions
        // (e.g. ".348861+00:00"), which ISO8601DateFormatter rejects; trim
        // to millisecond precision and retry.
        guard let normalized = normalizeFractionalSeconds(isoString) else {
            return nil
        }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: normalized)
    }

    private static func normalizeFractionalSeconds(_ value: String) -> String? {
        guard let dotIndex = value.firstIndex(of: ".") else {
            return nil
        }

        let start = value.index(after: dotIndex)
        var end = start
        while end < value.endIndex, value[end].isNumber {
            end = value.index(after: end)
        }

        let digits = value[start..<end]
        guard digits.count > 3 else {
            return nil
        }
        return String(value[..<start] + digits.prefix(3) + value[end...])
    }
}
