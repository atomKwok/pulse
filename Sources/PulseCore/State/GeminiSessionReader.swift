import CryptoKit
import Foundation
import SQLite3

/// Reads local Gemini CLI session files (`~/.gemini/tmp/<project>/chats/session-*.json`
/// and `.jsonl`) and Antigravity session metadata/transcripts in memory. Only metadata,
/// states and token counts are retained; no prompt or response text is stored or transmitted.
enum GeminiSessionParser {
    struct TokenCounts: Decodable {
        let input: Int?
        let output: Int?
        let cached: Int?
        let thoughts: Int?
        let tool: Int?
        let total: Int?

        /// Gemini CLI reports `input` inclusive of `cached` tokens, while `thoughts`
        /// are tracked separately and billed at the output rate.
        var usage: LocalTokenUsage {
            func clamp(_ value: Int?) -> Int { min(1_000_000_000, max(0, value ?? 0)) }
            let prompt = clamp(input)
            let read = min(prompt, clamp(cached))
            let uncached = (prompt - read) + clamp(tool)
            let generated = clamp(output) + clamp(thoughts)
            return LocalTokenUsage(input: uncached, output: generated, cacheWrite: 0, cacheRead: read)
        }
    }

    struct ToolCall: Decodable {
        let status: String?
    }

    struct Message: Decodable {
        let id: String?
        let timestamp: String?
        let type: String?
        let model: String?
        let tokens: TokenCounts?
        let toolCalls: [ToolCall]?
    }

    struct SessionFile: Decodable {
        let sessionId: String?
        let projectHash: String?
        let startTime: String?
        let lastUpdated: String?
        let summary: String?
        let messages: [Message]?
    }

    private struct JSONLLine: Decodable {
        let sessionId: String?
        let projectHash: String?
        let startTime: String?
        let lastUpdated: String?
        let summary: String?
        let id: String?
        let timestamp: String?
        let type: String?
        let model: String?
        let tokens: TokenCounts?
        let toolCalls: [ToolCall]?
        let message: Message?
    }

    struct ParsedSession {
        let sessionId: String
        let startTime: Date?
        let lastUpdated: Date?
        let summary: String?
        let messages: [Message]
    }

    static func parse(file: URL, data: Data) -> ParsedSession? {
        if file.pathExtension == "jsonl" {
            return parseJSONL(data: data, fallbackID: file.deletingPathExtension().lastPathComponent)
        }
        guard let decoded = try? JSONDecoder().decode(SessionFile.self, from: data) else { return nil }
        let id = decoded.sessionId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let sessionId = (id?.isEmpty == false ? id : nil) ?? file.deletingPathExtension().lastPathComponent
        return ParsedSession(
            sessionId: sessionId,
            startTime: UsageTimestamp.parseISODate(decoded.startTime),
            lastUpdated: UsageTimestamp.parseISODate(decoded.lastUpdated),
            summary: decoded.summary,
            messages: decoded.messages ?? []
        )
    }

    static func parseJSONL(data: Data, fallbackID: String) -> ParsedSession? {
        let decoder = JSONDecoder()
        var sessionId: String?
        var startTime: Date?
        var lastUpdated: Date?
        var summary: String?
        var messages: [Message] = []
        var sawRecord = false

        for line in data.split(separator: 10) where !line.isEmpty && line.count <= 4_194_304 {
            guard let record = try? decoder.decode(JSONLLine.self, from: line) else { continue }
            sawRecord = true
            if let id = record.sessionId, !id.isEmpty { sessionId = id }
            if let start = UsageTimestamp.parseISODate(record.startTime) { startTime = startTime ?? start }
            if let updated = UsageTimestamp.parseISODate(record.lastUpdated) { lastUpdated = updated }
            if let text = record.summary, !text.isEmpty { summary = text }
            if let wrapped = record.message {
                messages.append(wrapped)
            } else if record.tokens != nil || record.toolCalls != nil
                        || ["user", "gemini", "assistant", "info", "error"].contains(record.type ?? "") {
                messages.append(Message(
                    id: record.id,
                    timestamp: record.timestamp,
                    type: record.type,
                    model: record.model,
                    tokens: record.tokens,
                    toolCalls: record.toolCalls
                ))
            }
        }
        guard sawRecord else { return nil }
        return ParsedSession(
            sessionId: sessionId ?? fallbackID,
            startTime: startTime,
            lastUpdated: lastUpdated,
            summary: summary,
            messages: messages
        )
    }

    static func session(from parsed: ParsedSession, project: String?, modified: Date, now: Date) -> Session {
        let meaningful = parsed.messages.last { msg in
            guard let type = msg.type?.lowercased() else { return msg.toolCalls?.isEmpty == false }
            return type == "user" || type == "gemini" || type == "assistant"
        } ?? parsed.messages.last

        let messageDate = meaningful.flatMap { UsageTimestamp.parseISODate($0.timestamp) }
        let activityDate = [messageDate, parsed.lastUpdated, parsed.startTime, modified].compactMap { $0 }.max() ?? modified
        let age = max(0, now.timeIntervalSince(activityDate))

        let state: AgentState
        let toolStatuses = Set((meaningful?.toolCalls ?? []).compactMap { $0.status?.lowercased() })
        if !toolStatuses.isDisjoint(with: ["awaiting_approval", "confirming", "waiting_for_confirmation", "waiting"]) {
            state = age < 600 ? .waiting : .idle
        } else if !toolStatuses.isDisjoint(with: ["executing", "scheduled", "validating", "running", "in_progress"]) {
            state = age < 180 ? .working : .idle
        } else if meaningful?.type?.lowercased() == "user" {
            state = age < 120 ? .working : .idle
        } else {
            state = .idle
        }

        let turnID = meaningful?.id ?? meaningful?.timestamp
        return Session(
            id: parsed.sessionId,
            agent: .gemini,
            project: project ?? "",
            cli: true,
            state: state,
            turn: turnID,
            sessionName: parsed.summary,
            lastActivity: activityDate.timeIntervalSince1970
        )
    }

    static func projectMap(in geminiRoot: URL) -> [String: String] {
        let file = geminiRoot.appendingPathComponent("projects.json")
        var info = stat()
        guard lstat(file.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size <= 4_194_304,
              let data = try? Data(contentsOf: file),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let projects = json["projects"] as? [String: String] else {
            return [:]
        }
        var map: [String: String] = [:]
        for (path, slug) in projects {
            let folder = URL(fileURLWithPath: path).lastPathComponent
            guard !folder.isEmpty else { continue }
            map[slug] = folder
            map[sha256Hex(path)] = folder
        }
        return map
    }

    static func projectName(for projectDir: URL, registry: [String: String]) -> String? {
        let marker = projectDir.appendingPathComponent(".project_root")
        var info = stat()
        if lstat(marker.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size <= 4096,
           let raw = try? String(contentsOf: marker, encoding: .utf8) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let name = URL(fileURLWithPath: trimmed).lastPathComponent
                if !name.isEmpty { return name }
            }
        }
        let key = projectDir.lastPathComponent
        if let mapped = registry[key] { return mapped }
        return isSHA256Hex(key) ? nil : key
    }

    static func isSessionFile(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        guard name.hasPrefix("session-") else { return false }
        let ext = url.pathExtension
        return ext == "json" || ext == "jsonl"
    }

    private static func isSHA256Hex(_ value: String) -> Bool {
        value.count == 64 && value.allSatisfy { $0.isHexDigit }
    }

    private static func sha256Hex(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// Reads Antigravity (`agy` / `Antigravity.app` / Orca `agy-sessions`) session
/// metadata and `transcript.jsonl` accounting lines without retaining conversation text.
enum AntigravitySessionParser {
    struct Summary: Sendable {
        let id: String
        let title: String?
        let project: String?
        let status: String
        let notFullyIdle: Bool
        let killed: Bool
    }

    struct TranscriptEvent: Decodable {
        struct ToolCall: Decodable {
            let name: String?
        }
        let type: String?
        let status: String?
        let createdAt: String?
        let stepIndex: Int?
        let model: String?
        let inputTokens: Int?
        let outputTokens: Int?
        let cacheReadTokens: Int?
        let toolCalls: [ToolCall]?

        enum CodingKeys: String, CodingKey {
            case type, status, model
            case createdAt = "created_at"
            case stepIndex = "step_index"
            case inputTokens = "input_tokens"
            case outputTokens = "output_tokens"
            case cacheReadTokens = "cache_read_tokens"
            case toolCalls = "tool_calls"
        }

        /// Antigravity reports `input_tokens` excluding `cache_read_tokens`.
        var usage: LocalTokenUsage {
            func clamp(_ value: Int?) -> Int { min(1_000_000_000, max(0, value ?? 0)) }
            return LocalTokenUsage(
                input: clamp(inputTokens),
                output: clamp(outputTokens),
                cacheWrite: 0,
                cacheRead: clamp(cacheReadTokens)
            )
        }
    }

    struct TailMetadata: Sendable {
        let type: String
        let status: String?
        let date: Date?
        let stepIndex: Int?
        let toolNames: [String]
    }

    struct AppDataDir: Sendable {
        let url: URL
        let cli: Bool
    }

    static func appDataDirectories(in roots: [URL]) -> (directories: [AppDataDir], readableRoot: Bool) {
        let fm = FileManager.default
        var dirs: [AppDataDir] = []
        var readable = false

        for root in roots {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else { continue }
            let brain = root.appendingPathComponent("brain")
            let db = root.appendingPathComponent("conversation_summaries.db")
            if fm.fileExists(atPath: brain.path) || fm.fileExists(atPath: db.path) {
                readable = true
                dirs.append(AppDataDir(url: root, cli: root.lastPathComponent != "antigravity"))
                continue
            }
            guard let children = try? fm.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            readable = true
            for child in children.sorted(by: { $0.path < $1.path }) {
                guard let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                      values.isDirectory == true, values.isSymbolicLink != true else { continue }
                let childBrain = child.appendingPathComponent("brain")
                let childDB = child.appendingPathComponent("conversation_summaries.db")
                if fm.fileExists(atPath: childBrain.path) || fm.fileExists(atPath: childDB.path) {
                    dirs.append(AppDataDir(url: child, cli: true))
                }
            }
        }
        return (dirs, readable)
    }

    static func summaries(in appDataDir: URL) -> [String: Summary] {
        let dbFile = appDataDir.appendingPathComponent("conversation_summaries.db")
        var info = stat()
        guard lstat(dbFile.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return [:] }
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(dbFile.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return [:] }
        sqlite3_busy_timeout(db, 100)
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let sql = """
        SELECT conversation_id, title, workspace_uris, status, not_fully_idle, killed
        FROM conversation_summaries
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [:] }

        func text(_ col: Int32) -> String {
            sqlite3_column_text(stmt, col).map { String(cString: $0) } ?? ""
        }

        var result: [String: Summary] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = text(0)
            guard !id.isEmpty else { continue }
            let rawTitle = text(1).trimmingCharacters(in: .whitespacesAndNewlines)
            let project = primaryProject(fromWorkspaceURIs: text(2))
            result[id] = Summary(
                id: id,
                title: rawTitle.isEmpty ? nil : rawTitle,
                project: project,
                status: text(3),
                notFullyIdle: sqlite3_column_int(stmt, 4) != 0,
                killed: sqlite3_column_int(stmt, 5) != 0
            )
        }
        return result
    }

    static func primaryProject(fromWorkspaceURIs raw: String) -> String? {
        guard let data = raw.data(using: .utf8),
              let uris = try? JSONSerialization.jsonObject(with: data) as? [String] else {
            return nil
        }
        let paths = uris.compactMap { entry -> String? in
            if let url = URL(string: entry), url.isFileURL { return url.path }
            return entry.hasPrefix("/") ? entry : nil
        }
        let preferred = paths.first { path in
            !path.contains("/chat-scratch/") && !path.hasPrefix("/tmp/") && !path.contains("/.gemini/")
        } ?? paths.first
        guard let preferred else { return nil }
        let name = URL(fileURLWithPath: preferred).lastPathComponent
        return name.isEmpty ? nil : name
    }

    static func tailMetadata(in transcriptFile: URL) -> TailMetadata? {
        var info = stat()
        guard lstat(transcriptFile.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size > 0 else {
            return nil
        }
        let size = Int(info.st_size)
        let offset = max(0, size - 65_536)
        guard let handle = try? FileHandle(forReadingFrom: transcriptFile) else { return nil }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: UInt64(offset))) != nil,
              let data = try? handle.read(upToCount: size - offset) else { return nil }
        return lastEvent(in: data)
    }

    static func lastEvent(in data: Data) -> TailMetadata? {
        let decoder = JSONDecoder()
        for line in data.split(separator: 10).reversed() where !line.isEmpty && line.count <= 4_194_304 {
            guard let event = try? decoder.decode(TranscriptEvent.self, from: line),
                  let type = event.type, !type.isEmpty else { continue }
            return TailMetadata(
                type: type,
                status: event.status,
                date: UsageTimestamp.parseISODate(event.createdAt),
                stepIndex: event.stepIndex,
                toolNames: (event.toolCalls ?? []).compactMap(\.name)
            )
        }
        return nil
    }

    static func session(
        id: String,
        cli: Bool,
        tail: TailMetadata?,
        summary: Summary?,
        modified: Date,
        now: Date
    ) -> Session {
        let activityDate = [tail?.date, modified].compactMap { $0 }.max() ?? modified
        let age = max(0, now.timeIntervalSince(activityDate))
        let state = deriveState(tail: tail, summary: summary, age: age)
        let turn = tail?.stepIndex.map(String.init)
        return Session(
            id: id,
            agent: .gemini,
            project: summary?.project ?? "",
            cli: cli,
            state: state,
            turn: turn,
            sessionName: summary?.title,
            lastActivity: activityDate.timeIntervalSince1970
        )
    }

    static func deriveState(tail: TailMetadata?, summary: Summary?, age: TimeInterval) -> AgentState {
        if summary?.killed == true { return .idle }

        let summaryStatus = (summary?.status ?? "").uppercased()
        if summaryStatus.contains("WAITING") {
            return age < 600 ? .waiting : .idle
        }

        if let tail {
            let tailStatus = (tail.status ?? "").uppercased()
            if tailStatus.contains("WAITING") || tail.toolNames.contains("ask_question") {
                return age < 600 ? .waiting : .idle
            }
            if tail.type == "PLANNER_RESPONSE" {
                if !tail.toolNames.isEmpty {
                    return age < 180 ? .working : .idle
                }
                if tailStatus == "DONE" {
                    return .idle
                }
                return age < 180 ? .working : .idle
            }
            if tail.type == "USER_INPUT" || tail.type == "GENERIC" || tail.type == "SYSTEM_MESSAGE" {
                return age < 180 ? .working : .idle
            }
        }

        if summaryStatus.contains("RUNNING") || summary?.notFullyIdle == true {
            return age < 180 ? .working : .idle
        }
        return .idle
    }
}

/// Incrementally scans Gemini CLI chat logs under `~/.gemini/tmp/*/chats/session-*.json[l]`
/// and Antigravity `transcript.jsonl` files, keeping only compact per-message token counters.
actor GeminiTokenReader {
    private static let maxJSONFileSize = 67_108_864
    private static let plannerMarker = Data(#""PLANNER_RESPONSE""#.utf8)
    private static let outputMarker = Data(#""output_tokens""#.utf8)

    private struct Key: Hashable {
        let session: String
        let message: String
    }

    private struct Reading {
        let date: Date
        var tokens: LocalTokenUsage
        var model: String?
        var project: String?

        mutating func merge(_ other: Reading) {
            tokens.merge(other.tokens)
            if model == nil { model = other.model }
            if project == nil { project = other.project }
        }
    }

    private struct Cursor {
        var inode: ino_t
        var size: Int
        var offset: Int
        var modified: Date
        var historyStart: Date
        var project: String?
        var readings: [Dictionary<Key, Reading>.Element] = []
    }

    private var cursors: [URL: Cursor] = [:]
    private let decoder = JSONDecoder()

    func history(in geminiRoot: URL, antigravityRoots: [URL] = [], now: Date = Date()) -> TokenHistory? {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        guard let start = calendar.date(byAdding: .day, value: 1 - TokenHistory.days, to: today) else { return nil }

        var seen = Set<URL>()
        var combined: [Key: Reading] = [:]

        scanGeminiCLI(in: geminiRoot, start: start, now: now, seen: &seen, combined: &combined)
        scanAntigravity(in: antigravityRoots, start: start, now: now, seen: &seen, combined: &combined)

        cursors = cursors.filter { seen.contains($0.key) }
        var history = TokenHistory(today: today)
        for value in combined.values {
            let day = calendar.startOfDay(for: value.date)
            if let age = calendar.dateComponents([.day], from: day, to: today).day {
                history.include(
                    value.tokens.priced(model: value.model),
                    daysAgo: age,
                    hour: calendar.component(.hour, from: value.date),
                    model: value.model,
                    project: value.project
                )
            }
        }
        return history.daily.isEmpty ? nil : history
    }

    private func scanGeminiCLI(
        in geminiRoot: URL,
        start: Date,
        now: Date,
        seen: inout Set<URL>,
        combined: inout [Key: Reading]
    ) {
        let tmpRoot = geminiRoot.appendingPathComponent("tmp")
        guard let projects = try? FileManager.default.contentsOfDirectory(
            at: tmpRoot,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let registry = GeminiSessionParser.projectMap(in: geminiRoot)
        for projectDir in projects {
            if Task.isCancelled { return }
            guard let values = try? projectDir.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  values.isDirectory == true, values.isSymbolicLink != true else { continue }
            let chatsDir = projectDir.appendingPathComponent("chats")
            guard let files = try? FileManager.default.contentsOfDirectory(
                at: chatsDir,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            let project = GeminiSessionParser.projectName(for: projectDir, registry: registry)
            for file in files where GeminiSessionParser.isSessionFile(file) {
                if Task.isCancelled { return }
                guard let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                      modified >= start else { continue }
                seen.insert(file)
                autoreleasepool { updateGeminiCLIFile(file, modified: modified, start: start, project: project) }
                guard let cursor = cursors[file] else { continue }
                for (key, reading) in cursor.readings where reading.date >= start && reading.date <= now {
                    combined[key, default: reading].merge(reading)
                }
            }
        }
    }

    private func scanAntigravity(
        in roots: [URL],
        start: Date,
        now: Date,
        seen: inout Set<URL>,
        combined: inout [Key: Reading]
    ) {
        let discovered = AntigravitySessionParser.appDataDirectories(in: roots).directories
        for appData in discovered {
            if Task.isCancelled { return }
            let brainDir = appData.url.appendingPathComponent("brain")
            guard let conversations = try? FileManager.default.contentsOfDirectory(
                at: brainDir,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            var summaries: [String: AntigravitySessionParser.Summary]?
            for convDir in conversations {
                if Task.isCancelled { return }
                let transcript = convDir.appendingPathComponent(".system_generated/logs/transcript.jsonl")
                guard let modified = try? transcript.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                      modified >= start else { continue }
                if summaries == nil {
                    summaries = AntigravitySessionParser.summaries(in: appData.url)
                }
                let convID = convDir.lastPathComponent
                let project = summaries?[convID]?.project
                seen.insert(transcript)
                autoreleasepool {
                    updateAntigravityTranscript(transcript, conversationID: convID, modified: modified, start: start, project: project)
                }
                guard let cursor = cursors[transcript] else { continue }
                for (key, reading) in cursor.readings where reading.date >= start && reading.date <= now {
                    combined[key, default: reading].merge(reading)
                }
            }
        }
    }

    private func updateGeminiCLIFile(_ file: URL, modified: Date, start: Date, project: String?) {
        var info = stat()
        guard lstat(file.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size <= Self.maxJSONFileSize else {
            cursors[file] = nil
            return
        }
        let size = Int(info.st_size)
        if var existing = cursors[file],
           start >= existing.historyStart,
           existing.inode == info.st_ino,
           existing.size == size,
           existing.modified == modified,
           existing.project == project {
            if start > existing.historyStart {
                existing.readings = existing.readings.filter { $0.value.date >= start }
                existing.historyStart = start
                cursors[file] = existing
            }
            return
        }

        guard let data = try? Data(contentsOf: file),
              let parsed = GeminiSessionParser.parse(file: file, data: data) else {
            cursors[file] = nil
            return
        }

        var readings: [Key: Reading] = [:]
        var activeModel: String?
        for (index, message) in parsed.messages.enumerated() {
            if let model = message.model, !model.isEmpty { activeModel = model }
            guard let counts = message.tokens else { continue }
            let tokens = counts.usage
            guard tokens.total > 0 else { continue }
            guard let date = UsageTimestamp.parseISODate(message.timestamp)
                    ?? parsed.lastUpdated
                    ?? parsed.startTime,
                  date >= start else { continue }
            let messageKey = message.id.flatMap { $0.isEmpty ? nil : $0 }
                ?? "\(message.timestamp ?? ""):\(index)"
            let key = Key(session: parsed.sessionId, message: messageKey)
            let reading = Reading(date: date, tokens: tokens, model: message.model ?? activeModel, project: project)
            readings[key, default: reading].merge(reading)
        }

        cursors[file] = Cursor(
            inode: info.st_ino,
            size: size,
            offset: size,
            modified: modified,
            historyStart: start,
            project: project,
            readings: Array(readings)
        )
    }

    private func updateAntigravityTranscript(
        _ file: URL,
        conversationID: String,
        modified: Date,
        start: Date,
        project: String?
    ) {
        var info = stat()
        guard lstat(file.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            cursors[file] = nil
            return
        }
        let size = Int(info.st_size)
        var cursor = cursors.removeValue(forKey: file) ?? Cursor(
            inode: info.st_ino, size: 0, offset: 0, modified: .distantPast, historyStart: start, project: project
        )
        if start >= cursor.historyStart, cursor.inode == info.st_ino, size == cursor.size,
           cursor.modified == modified, cursor.project == project {
            if start > cursor.historyStart {
                cursor.readings = cursor.readings.filter { $0.value.date >= start }
                cursor.historyStart = start
            }
            cursors[file] = cursor
            return
        }
        if start < cursor.historyStart || cursor.inode != info.st_ino || size < cursor.size || cursor.project != project {
            cursor = Cursor(inode: info.st_ino, size: 0, offset: 0, modified: .distantPast, historyStart: start, project: project)
        }
        guard let handle = try? FileHandle(forReadingFrom: file) else { return }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: UInt64(cursor.offset))) != nil else { return }

        var readings = Dictionary(uniqueKeysWithValues: cursor.readings.lazy
            .filter { $0.value.date >= start }
            .map { ($0.key, $0.value) })
        cursor.readings = []

        var buffer = Data()
        var position = cursor.offset
        var skipLongLine = false

        func parseLine(_ line: Data) {
            guard line.range(of: Self.plannerMarker) != nil,
                  line.range(of: Self.outputMarker) != nil,
                  let event = try? decoder.decode(AntigravitySessionParser.TranscriptEvent.self, from: line),
                  event.type == "PLANNER_RESPONSE",
                  let date = UsageTimestamp.parseISODate(event.createdAt),
                  date >= start else { return }
            let tokens = event.usage
            guard tokens.total > 0 else { return }
            let messageKey = event.stepIndex.map { "step:\($0)" } ?? (event.createdAt ?? "")
            guard !messageKey.isEmpty else { return }
            let key = Key(session: conversationID, message: messageKey)
            let reading = Reading(date: date, tokens: tokens, model: event.model, project: project)
            readings[key, default: reading].merge(reading)
        }

        func consume(_ bytes: Data) {
            position += bytes.count
            buffer.append(bytes)
            var begin = buffer.startIndex
            while let newline = buffer[begin...].firstIndex(of: 10) {
                if !skipLongLine { parseLine(Data(buffer[begin..<newline])) }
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

        while position < size && !Task.isCancelled {
            guard let bytes = try? handle.read(upToCount: min(1_048_576, size - position)), !bytes.isEmpty else { return }
            consume(bytes)
        }
        if Task.isCancelled { return }
        if !skipLongLine && !buffer.isEmpty { parseLine(buffer) }

        cursor.historyStart = start
        cursor.readings = Array(readings)
        cursor.size = size
        cursor.modified = modified
        cursor.project = project
        cursors[file] = cursor
    }
}
