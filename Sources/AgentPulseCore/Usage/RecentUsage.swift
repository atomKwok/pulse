import Foundation

extension CodexUsageProbe {
    /// Use only recent, timestamped account snapshots when the server is
    /// temporarily offline. Never estimate limits from token counts.
    func recentLimits(now: Date = Date()) -> CodexRateLimits? {
        let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        var candidates: [(URL, Date)] = []
        for folder in SessionMonitor.logFolders(root: root, now: now) {
            let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])
            for file in files ?? [] where file.pathExtension == "jsonl" {
                if let stamp = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                   now.timeIntervalSince(stamp) < 900 { candidates.append((file, stamp)) }
            }
        }
        var newest = now.addingTimeInterval(-900)
        var result: CodexRateLimits?
        for (file, _) in candidates.sorted(by: { $0.1 > $1.1 }).prefix(6) {
            guard let handle = try? FileHandle(forReadingFrom: file) else { continue }
            defer { try? handle.close() }
            guard let end = try? handle.seekToEnd(),
                  (try? handle.seek(toOffset: end > 524288 ? end - 524288 : 0)) != nil,
                  let data = try? handle.read(upToCount: 524288) else { continue }
            for line in data.split(separator: 10).reversed() {
                guard line.range(of: Data(#""rate_limits""#.utf8)) != nil,
                      let record = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                      record["type"] as? String == "event_msg",
                      let stamp = ClaudeUsageProbe.parseISODate(record["timestamp"] as? String),
                      stamp > newest, stamp <= now,
                      let payload = record["payload"] as? [String: Any],
                      let bucket = payload["rate_limits"] as? [String: Any],
                      let limits = logLimits(bucket, now: now) else { continue }
                newest = stamp
                result = limits
                break
            }
        }
        return result
    }

    func logLimits(_ bucket: [String: Any], now: Date = Date()) -> CodexRateLimits? {
        guard (bucket["limit_id"] as? String ?? "codex") == "codex" else { return nil }
        func parse(_ key: String) -> CodexRateLimitWindow? {
            guard let window = bucket[key] as? [String: Any],
                  let percent = numericValue(window["used_percent"]) else { return nil }
            let reset = numericValue(window["resets_at"]).map(Date.init(timeIntervalSince1970:))
            if let reset, reset <= now { return nil }
            return CodexRateLimitWindow(usedPercent: min(100, max(0, percent)), resetsAt: reset,
                                       durationMinutes: numericValue(window["window_minutes"]))
        }
        let limits = CodexRateLimits(primary: parse("primary"), secondary: parse("secondary"),
                                     planType: bucket["plan_type"] as? String)
        return limits.weekly == nil && limits.fiveHour == nil ? nil : limits
    }
}
