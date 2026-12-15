import Foundation
import libzstd
@testable import PulseCore

enum LocalTokenFixtures {
    static func samples() async throws -> [LocalTokenUsage?] {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("project/subagents")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = folder.appendingPathComponent("test.jsonl")
        let time = Date()
        func record(_ id: String, output: Int, daysAgo: Int = 0, model: String = "example") -> String {
            let date = Calendar.current.date(byAdding: .day, value: -daysAgo, to: time)!
            let timestamp = ISO8601DateFormatter().string(from: date)
            return """
            {"type":"assistant","timestamp":"\(timestamp)","requestId":"req","message":{"id":"\(id)","model":"\(model)","usage":{"input_tokens":10,"cache_read_input_tokens":80,"cache_creation_input_tokens":10,"output_tokens":\(output)}}}
            """ + "\n"
        }
        let reader = LocalTokenReader()
        var results = [await reader.history(in: [root], now: time)?.totals[.week]]
        let records = [
            "not JSON\n", record("1", output: 1), record("1", output: 5),
            record("2", output: 3, daysAgo: 7), record("3", output: 4, model: "<synthetic>")
        ]
        try Data(records.joined().utf8).write(to: file)
        try Data(record("1", output: 5).utf8).write(to: root.appendingPathComponent("dup.jsonl"))
        results.append(await reader.history(in: [root], now: time)?.totals[.week])
        let next = Data(record("4", output: 9, daysAgo: 6).utf8)
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: next.prefix(42))
        results.append(await reader.history(in: [root], now: time)?.totals[.week])
        try handle.write(contentsOf: next.dropFirst(42))
        results.append(await reader.history(in: [root], now: time)?.totals[.week])
        try handle.write(contentsOf: Data(record("4", output: 12, daysAgo: 6).utf8))
        try handle.close()
        results.append(await reader.history(in: [root], now: time)?.totals[.week])
        results.append(await reader.history(in: [root], now: time)?.totals[.week])
        results.append(await reader.history(in: [root], now: Calendar.current.date(byAdding: .day, value: 8, to: time)!)?.totals[.week])
        // Move the six-day-old reply outside the window, then restore it.
        for offset in [84, 0] {
            let now = Calendar.current.date(byAdding: .day, value: offset, to: time)!
            results.append(await reader.history(in: [root], now: now)?.totals[.quarter])
        }
        return results
    }

    static func historyForActiveOrganization(_ org: String? = "a") -> AgentUsageSnapshot? {
        let now = Date().timeIntervalSince1970 * 1000
        let history: [String: Any] = [
            "version": 2,
            "samples": [
                ["org": "a", "t": now - 2000, "u": ["sd": 30.0]],
                ["org": "a", "t": now - 4000, "u": ["sd": 20.0]],
                ["org": "b", "t": now - 1000, "u": ["sd": 55.0]]
            ]
        ]
        return ClaudeAccountUsage.desktop(history, org: org, plan: "Pro")
    }
}

extension LocalTokenFixtures {
    static func midnightReport(_ period: TokenPeriod) -> TokenReport {
        let calendar = Calendar.current
        let now = calendar.startOfDay(for: Date())
        var previous = TokenHistory(today: calendar.date(byAdding: .day, value: -1, to: now)!)
        previous.include(.init(input: 100), daysAgo: 0, hour: 23, model: "Earlier", project: "Old")
        previous.include(.init(input: 500), daysAgo: 6, project: "Outside")
        var current = TokenHistory(today: now)
        current.include(.init(input: 20), daysAgo: 0, hour: 0, project: "New")
        return TokenReport(histories: [.claude: previous, .codex: current], period: period, metric: .tokens, now: now)
    }

    static func mixedHistory() async throws -> [Int?] {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("mixed.jsonl")
        let now = Date()
        let stamp = now.ISO8601Format()
        func total(_ count: Int) -> String {
            #"{"timestamp":"\#(stamp)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":\#(count)}}}}"#
        }
        let response = #"{"timestamp":"\#(stamp)","type":"token_usage_record","payload":{"response_id":"second","usage":{"input_tokens":20}}}"#
        let reader = LocalTokenReader(agent: .codex)
        try Data((total(100) + "\n").utf8).write(to: file)
        let before = await reader.history(in: [root], now: now)
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data([response, response, total(120)].joined(separator: "\n").utf8))
        try handle.close()
        let incremental = await reader.history(in: [root], now: now)
        let fresh = await LocalTokenReader(agent: .codex).history(in: [root], now: now)
        return [before, incremental, fresh].map { $0?.totals[.today]?.total }
    }

    static func rolloutHistory() async throws -> TokenHistory? {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date()
        func record(_ days: Int, _ id: String) -> String {
            let date = Calendar.current.date(byAdding: .day, value: -days, to: now)!
            let timestamp = ISO8601DateFormatter().string(from: date)
            return """
            {"timestamp":"\(timestamp)","type":"token_usage_record","payload":{"response_id":"\(id)","usage":{"input_tokens":100,"cached_input_tokens":80,"cache_write_input_tokens":5,"output_tokens":20,"reasoning_output_tokens":10,"total_tokens":120}}}
            """
        }
        func total(_ n: Int) -> String {
            let date = ISO8601DateFormatter().string(from: now)
            return """
            {"timestamp":"\(date)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":\(n),"output_tokens":10}}}}
            """
        }
        let context = #"{"timestamp":"\#(ISO8601DateFormatter().string(from: now))","type":"turn_context","payload":{"model":"gpt-6.2-sol"}}"#
        let entries = [context, record(0,"a"), record(0,"a"), total(100), record(1,"b"),
                       record(6,"c"), record(7,"d"), record(29,"e"), record(30,"f")]
        try entries.joined(separator: "\n").write(to: root.appendingPathComponent("modern.jsonl"), atomically: true, encoding: .utf8)
        let legacy = [total(40), total(40), total(50)]
        try legacy.joined(separator: "\n").write(to: root.appendingPathComponent("legacy.jsonl"), atomically: true, encoding: .utf8)
        let reader = LocalTokenReader(agent: .codex)
        return await reader.history(in: [root], now: now)
    }
}

extension LocalTokenFixtures {
    static func archiveChecks() async throws -> [TokenHistory?] {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date()
        let date = ISO8601DateFormatter().string(from: now.addingTimeInterval(-40 * 86400))
        let record = """
        {"timestamp":"\(date)","type":"token_usage_record","payload":{"model":"gpt-6.2-sol","response_id":"r1","usage":{"input_tokens":890,"output_tokens":110}}}
        """ + "\n"
        let data = Data((String(repeating: " ", count: 260_000) + "\n" + record).utf8)
        var compressed = Data(count: ZSTD_compressBound(data.count))
        let size = compressed.withUnsafeMutableBytes { output in
            data.withUnsafeBytes { input in
                ZSTD_compress(output.baseAddress, output.count, input.baseAddress, input.count, 1)
            }
        }
        guard ZSTD_isError(size) == 0 else { throw CompressedSession.Failure.invalidStream }
        compressed.count = size
        let file = root.appendingPathComponent("rollout.jsonl.zst")
        try compressed.write(to: file)
        let reader = LocalTokenReader(agent: .codex)
        var checks = [await reader.history(in: [root], now: now)]
        checks.append(await reader.history(in: [root], now: now))
        let copy = root.appendingPathComponent("rollout.jsonl")
        try data.write(to: copy)
        checks.append(await reader.history(in: [root], now: now))
        try FileManager.default.removeItem(at: copy)
        try compressed.dropLast().write(to: file, options: .atomic)
        checks.append(await reader.history(in: [root], now: now))
        try (compressed + compressed).write(to: file, options: .atomic)
        checks.append(await reader.history(in: [root], now: now))
        return checks
    }
}
