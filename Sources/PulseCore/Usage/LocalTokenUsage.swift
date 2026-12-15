import Foundation

struct LocalTokenUsage: Sendable, Equatable {
    var input = 0
    var output = 0
    var cacheWrite = 0
    var cacheRead = 0
    var nanoUSD: Int64 = 0
    var pricedTokens = 0
    var total: Int { input + output + cacheWrite + cacheRead }
    mutating func add(_ other: Self) {
        nanoUSD += other.nanoUSD
        pricedTokens += other.pricedTokens
        input += other.input
        output += other.output
        cacheRead += other.cacheRead
        cacheWrite += other.cacheWrite
    }

    mutating func merge(_ other: Self) {
        input = max(input, other.input)
        output = max(output, other.output)
        cacheWrite = max(cacheWrite, other.cacheWrite)
        cacheRead = max(cacheRead, other.cacheRead)
    }
}

/// Incrementally scan local replies. Cursors contain token counters, dates and
/// response identifiers only. No transcript content is stored or transmitted.
actor LocalTokenReader {
    private let agent: AgentKind

    init(agent: AgentKind = .claude) {
        self.agent = agent
    }

    private struct Reply: Decodable {
        struct Message: Decodable {
            let id: String?
            let model: String?
            let usage: Counts
        }
        struct Counts: Decodable {
            struct Cache: Decodable {
                let ephemeral_1h_input_tokens: Int?
            }
            let cache_creation: Cache?
            let input_tokens: Int?
            let output_tokens: Int?
            let cache_creation_input_tokens: Int?
            let cache_read_input_tokens: Int?
        }
        let type: String
        let timestamp: String
        let requestId: String?
        let cwd: String?
        let message: Message
    }

    private struct Key: Hashable {
        let message: String
        let request: String
    }

    private struct Reading {
        let date: Date
        var tokens: LocalTokenUsage
        var model: String?
        var project: String?
        var longWrites = 0

        mutating func merge(_ other: Reading) {
            tokens.merge(other.tokens)
            longWrites = max(longWrites, other.longWrites)
            if model == nil { model = other.model }
            if project == nil { project = other.project }
        }
    }

    private struct Cursor {
        let name: String
        var inode: ino_t
        var size = 0
        var offset = 0
        var modified = Date.distantPast
        var historyStart: Date
        // Keep only populated entries between scans. Hash tables are needed
        // only while merging updates or deduplicating across files.
        var readings: [Dictionary<Key, Reading>.Element] = []
        var lastTotal = LocalTokenUsage()
        var hasResponseRecords = false
        var turnModel: String?
        var project: String?
    }

    private var cursors: [URL: Cursor] = [:]
    private let decoder = JSONDecoder()
    private let fractional: ISO8601DateFormatter = {
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return parser
    }()
    private let standard = ISO8601DateFormatter()
    private let marker = Data(#""usage""#.utf8)
    private let assistant = Data(#""assistant""#.utf8)

    func history(in roots: [URL], now: Date = Date()) -> TokenHistory? {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        guard let start = calendar.date(byAdding: .day, value: 1 - TokenHistory.days, to: today) else { return nil }
        var incomplete = false
        var seen = Set<URL>()
        var combined: [Key: Reading] = [:]
        for root in roots {
            guard let files = FileManager.default.enumerator(at: root,
                includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) else { continue }
            for case let file as URL in files {
                let compressed = agent == .codex && file.lastPathComponent.hasSuffix(".jsonl.zst")
                guard compressed || file.pathExtension == "jsonl" else { continue }
                if Task.isCancelled { return nil }
                guard let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                      modified >= start else { continue }
                seen.insert(file)
                autoreleasepool { update(file, modified: modified, start: start, compressed: compressed) }
                if compressed && cursors[file] == nil { incomplete = true }
                guard let cursor = cursors[file] else { continue }
                for (key, reading) in cursor.readings where reading.date >= start && reading.date <= now {
                    combined[key, default: reading].merge(reading)
                }
            }
        }
        cursors = cursors.filter { seen.contains($0.key) }
        var history = TokenHistory(today: today, incomplete: incomplete)
        for value in combined.values {
            let day = calendar.startOfDay(for: value.date)
            if let age = calendar.dateComponents([.day], from: day, to: today).day {
                history.include(value.tokens.priced(model: value.model, longWrites: value.longWrites),
                                daysAgo: age, hour: calendar.component(.hour, from: value.date),
                                model: value.model, project: value.project)
            }
        }
        return !history.daily.isEmpty || incomplete ? history : nil
    }

    private func update(_ file: URL, modified: Date, start: Date, compressed: Bool) {
        var info = stat()
        guard lstat(file.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            cursors[file] = nil
            return
        }
        let name = compressed ? file.deletingPathExtension().lastPathComponent : file.lastPathComponent
        let size = Int(info.st_size)
        var cursor = cursors.removeValue(forKey: file) ?? Cursor(name: name, inode: info.st_ino, historyStart: start)
        // The history window can move even if the file has not changed.
        // Re-read earlier records if a clock or time zone change expands it.
        if start >= cursor.historyStart, cursor.inode == info.st_ino, size == cursor.size, cursor.modified == modified {
            if start > cursor.historyStart {
                cursor.readings = cursor.readings.filter { $0.value.date >= start }
                cursor.historyStart = start
            }
            cursors[file] = cursor
            return
        }
        if start < cursor.historyStart || compressed || cursor.inode != info.st_ino || size <= cursor.size {
            cursor = Cursor(name: name, inode: info.st_ino, historyStart: start)
        }
        guard let handle = try? FileHandle(forReadingFrom: file) else { return }
        defer { try? handle.close() }
        var readings = Dictionary(uniqueKeysWithValues: cursor.readings.lazy
            .filter { $0.value.date >= start }
            .map { ($0.key, $0.value) })
        cursor.readings = []
        var buffer = Data()
        var position = cursor.offset
        var skipLongLine = false
        func consume(_ bytes: Data) {
            position += bytes.count
            buffer.append(bytes)
            var begin = buffer.startIndex
            while let newline = buffer[begin...].firstIndex(of: 10) {
                if !skipLongLine { parse(buffer[begin..<newline], into: &cursor, readings: &readings, start: start) }
                skipLongLine = false
                begin = newline + 1
            }
            cursor.offset = position - (buffer.endIndex - begin)
            buffer = Data(buffer[begin...])
            if buffer.count > 4_194_304 {
                buffer.removeAll()
                skipLongLine = true
            }
        }
        if compressed {
            do {
                try CompressedSession.read(handle, consume: consume)
            } catch { return }
        } else {
            guard (try? handle.seek(toOffset: UInt64(cursor.offset))) != nil else { return }
            while position < size && !Task.isCancelled {
                guard let bytes = try? handle.read(upToCount: min(1_048_576, size - position)), !bytes.isEmpty else { return }
                consume(bytes)
            }
        }
        if Task.isCancelled { return }
        if !skipLongLine && !buffer.isEmpty { parse(buffer, into: &cursor, readings: &readings, start: start) }
        cursor.historyStart = start
        cursor.readings = Array(readings)
        cursor.size = size
        cursor.modified = modified
        cursors[file] = cursor
    }

    private func parse(_ line: Data, into cursor: inout Cursor, readings: inout [Key: Reading], start: Date) {
        if agent == .codex {
            parseRollout(line, into: &cursor, readings: &readings, start: start)
            return
        }
        guard line.range(of: marker) != nil, line.range(of: assistant) != nil,
              let reply = try? decoder.decode(Reply.self, from: line), reply.type == "assistant",
              let model = reply.message.model, !model.isEmpty, !model.hasPrefix("<"),
              let date = fractional.date(from: reply.timestamp) ?? standard.date(from: reply.timestamp), date >= start else { return }
        let key = Key(message: reply.message.id ?? "", request: reply.requestId ?? "")
        guard !key.message.isEmpty || !key.request.isEmpty else { return }
        let usage = reply.message.usage
        func count(_ value: Int?) -> Int { min(max(0, value ?? 0), 1_000_000_000) }
        let tokens = LocalTokenUsage(input: count(usage.input_tokens), output: count(usage.output_tokens),
                                     cacheWrite: count(usage.cache_creation_input_tokens),
                                     cacheRead: count(usage.cache_read_input_tokens))
        let reading = Reading(date: date, tokens: tokens, model: model, project: Self.folder(reply.cwd),
                              longWrites: usage.cache_creation?.ephemeral_1h_input_tokens ?? 0)
        readings[key, default: reading].merge(reading)
    }

    // Retain only the working directory's final component for the ranking.
    private static func folder(_ cwd: String?) -> String? {
        guard let last = cwd?.split(separator: "/").last else { return nil }
        return String(last)
    }

    private let responseItem = Data(#""type":"response_item""#.utf8)
    private let sessionMarker = Data(#""session_meta""#.utf8)
    private let contextMarker = Data(#""turn_context""#.utf8)
    private let responseMarker = Data(#""token_usage_record""#.utf8)
    private let totalMarker = Data(#""token_count""#.utf8)

    private func parseRollout(_ line: Data, into cursor: inout Cursor, readings: inout [Key: Reading], start: Date) {
        // Tool outputs can be megabytes long and never carry accounting records.
        if line.prefix(128).range(of: responseItem) != nil { return }
        guard line.range(of: contextMarker) != nil || line.range(of: sessionMarker) != nil
                || line.range(of: responseMarker) != nil
                || (!cursor.hasResponseRecords && line.range(of: totalMarker) != nil),
              let event = try? decoder.decode(RolloutTokens.self, from: line),
              let date = fractional.date(from: event.timestamp) ?? standard.date(from: event.timestamp) else { return }
        let payload = event.payload
        if event.type == "session_meta" || event.type == "turn_context" {
            if let folder = Self.folder(payload.cwd) { cursor.project = folder }
            cursor.turnModel = payload.model
            return
        }
        let tokens: LocalTokenUsage
        let key: Key
        if event.type == "token_usage_record", let counts = payload.usage {
            // Keep legacy increments before the format switch. Subsequent
            // snapshots repeat the per-response records and are skipped.
            cursor.hasResponseRecords = true
            let id = payload.response_id ?? ""
            let fallback = (payload.session_id ?? cursor.name) + ":" + event.timestamp
            key = Key(message: "response", request: id.isEmpty ? fallback : id)
            tokens = counts.usage
        } else if !cursor.hasResponseRecords, event.type == "event_msg", payload.type == "token_count",
                  let info = payload.info, let total = info.total_token_usage?.usage {
            let old = cursor.lastTotal
            cursor.lastTotal = total
            guard total.total > old.total else { return }
            tokens = info.last_token_usage?.usage ?? LocalTokenUsage(
                input: max(0, total.input - old.input), output: max(0, total.output - old.output),
                cacheWrite: max(0, total.cacheWrite - old.cacheWrite), cacheRead: max(0, total.cacheRead - old.cacheRead))
            key = Key(message: "total:" + cursor.name, request: event.timestamp + ":" + String(total.total))
        } else { return }
        guard date >= start else { return }
        let reading = Reading(date: date, tokens: tokens, model: payload.model ?? cursor.turnModel,
                              project: Self.folder(payload.cwd) ?? cursor.project)
        readings[key, default: reading].merge(reading)
    }
}
