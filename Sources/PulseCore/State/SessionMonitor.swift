import Foundation
import SQLite3

/// Only session metadata crosses into the UI. The actor serializes reads,
/// including fallback reads on versions without the history index.
actor SessionMonitor {
    private let reader = RolloutReader()
    private let locations: SessionLocations
    private var index: SessionIndex?
    private var discoverAfter = Date.distantPast
    private var previousStamp: [Date?] = []
    private var logPaths: [String] = []
    private var namesFile: URL { locations.codex.appendingPathComponent("session_index.jsonl") }
    private var namesStamp: Date?
    private var threadNames: [String: String] = [:]
    private var lastScan = Date.distantPast
    private var records: [URL: (date: Date, record: ClaudeRecord)] = [:]
    private var writerChecks: [String: (turn: String?, checked: Date, owner: pid_t?)] = [:]
    private var missingWriters: [String: Date] = [:]
    private(set) var indexedSource = false
    private(set) var disconnected = Set<AgentKind>()

    init(locations: SessionLocations = SessionLocations()) {
        self.locations = locations
    }

    struct ClaudeRecord: Decodable {
        let sessionId: String
        let pid: Int32
        let cwd: String
        let entrypoint: String?
        let status: String?
        let startedAt: Double?
        let updatedAt: Double?
        let kind: String?
        let projectName: String?
        let name: String?

        var session: Session {
            let state: AgentState
            switch status {
            case "busy", "working", "running": state = .working
            case "waiting", "needs_input", "waiting_for_input", "needs_attention", "blocked": state = .waiting
            default: state = .idle
            }
            return Session(id: sessionId, agent: .claude, project: URL(fileURLWithPath: cwd).lastPathComponent,
                           cli: entrypoint != "claude-desktop", pid: pid, state: state, projectName: projectName, sessionName: name,
                           lastActivity: (updatedAt ?? startedAt ?? 0) / 1000)
        }
    }

    func health(for agents: Set<AgentKind>) -> [AgentKind: ActivitySource] {
        Dictionary(uniqueKeysWithValues: agents.map { agent in
            let source: ActivitySource = agent == .claude ? .metadata : (indexedSource ? .index : .logs)
            return (agent, disconnected.contains(agent) ? .unavailable : source)
        })
    }

    private var metadataPaths = Set<String>()

    func watchedPaths(for agents: Set<AgentKind>) -> Set<String> {
        var paths = Set<String>()
        if agents.contains(.claude) {
            paths = metadataPaths.union([locations.claude.appendingPathComponent("sessions").path])
        }
        guard agents.contains(.codex) else { return paths }
        paths.insert(locations.codex.path)
        paths.formUnion(index?.paths ?? [])
        paths.formUnion(logPaths)
        paths.insert(namesFile.path)
        if previousStamp.isEmpty {
            for folder in Self.logFolders(root: locations.codex, now: Date()) {
                paths.insert(folder.path)
                let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
                for name in files.suffix(64) where name.hasSuffix(".jsonl") {
                    paths.insert(folder.appendingPathComponent(name).path)
                }
            }
        }
        return paths
    }

    func claude() -> [Session] {
        let folder = locations.claude.appendingPathComponent("sessions")
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]) else {
            records = [:]
            metadataPaths = []
            disconnected.insert(.claude)
            return []
        }
        disconnected.remove(.claude)
        metadataPaths = Set(files.filter { $0.pathExtension == "json" }.map(\.path))
        records = records.filter { metadataPaths.contains($0.key.path) }
        var sessions: [Session] = []
        for file in files where file.pathExtension == "json" {
            guard let fileInfo = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]),
                  fileInfo.isRegularFile == true, let bytes = fileInfo.fileSize, bytes <= 1_048_576,
                  let date = fileInfo.contentModificationDate else { continue }
            if records[file]?.date != date, let data = try? Data(contentsOf: file),
               let record = try? JSONDecoder().decode(ClaudeRecord.self, from: data) {
                records[file] = (date, record)
            }
            guard let record = records[file]?.record else { continue }
            guard record.kind != "sdk", record.entrypoint != "sdk-cli", record.pid > 1, kill(record.pid, 0) == 0 else { continue }
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout.size(ofValue: info))
            if proc_pidinfo(record.pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
               let start = record.startedAt, Double(info.pbi_start_tvsec) > start / 1000 + 2 { continue }
            sessions.append(record.session)
        }
        return sessions
    }

    func codex(now: Date = Date(), force: Bool = false) -> [Session]? {
        let root = locations.codex
        if index == nil || now >= discoverAfter || (force && !indexedSource) {
            let found = SessionIndex.discover(in: root)
            if found != index { previousStamp = [] }
            index = found
            discoverAfter = now.addingTimeInterval(60)
        }
        if let index {
            func modified(_ path: String) -> Date? {
                (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            }
            let databaseStamp = (index.paths + [namesFile.path]).map(modified)
            let stamp = databaseStamp + logPaths.map(modified)
            guard force || stamp != previousStamp || now.timeIntervalSince(lastScan) > 30 else { return nil }
            var logs: [String] = []
            if let rows = Self.indexed(root: root, now: now, index: index, reader: reader, onLog: { path in
                if logs.count < 64 { logs.append(path) }
            }) {
                let currentStamp = logs == logPaths ? stamp : databaseStamp + logs.map(modified)
                previousStamp = rows.isEmpty ? [] : currentStamp
                logPaths = logs
                lastScan = now
                let result = rows.isEmpty ? rollouts(root: root, now: now) : rows
                indexedSource = !rows.isEmpty || result.isEmpty
                disconnected.remove(.codex)
                return reconcile(named(result), now: now)
            }
            if !previousStamp.isEmpty && now.timeIntervalSince(lastScan) < 60 { return nil }
            previousStamp = []
        }
        indexedSource = false
        let rows = rollouts(root: root, now: now)
        if rows.isEmpty { disconnected.insert(.codex) } else { disconnected.remove(.codex) }
        return reconcile(named(rows), now: now)
    }

    // Log headers often predate the first thread name. The separate name
    // index remains available during history rebuilds and database contention.
    private func named(_ rows: [Session]) -> [Session] {
        guard rows.contains(where: { $0.displayName == nil }),
              let attrs = try? namesFile.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]),
              attrs.isRegularFile == true, attrs.isSymbolicLink != true,
              let stamp = attrs.contentModificationDate else { return rows }
        if stamp != namesStamp {
            struct Record: Decodable {
                let id: String
                let thread_name: String
            }
            guard let file = try? FileHandle(forReadingFrom: namesFile) else { return rows }
            defer { try? file.close() }
            let limit = 4 * 1024 * 1024
            guard let end = try? file.seekToEnd(),
                  (try? file.seek(toOffset: end > limit ? end - UInt64(limit) : 0)) != nil,
                  let data = try? file.read(upToCount: limit) else { return rows }
            let decoder = JSONDecoder()
            var names: [String: String] = [:]
            for line in data.split(separator: 10) {
                guard let record = try? decoder.decode(Record.self, from: line) else { continue }
                names[record.id] = record.thread_name
            }
            threadNames = names
            namesStamp = stamp
        }
        return rows.map { row in
            guard row.displayName == nil, let name = threadNames[row.id] else { return row }
            var result = row
            result.sessionName = name
            return result
        }
    }

    // A historic in-progress row alone is not proof of a live turn. Where the
    // client provides writer files, require two negative checks separated by
    // a grace period. Never time out a quiet but live writer.
    func reconcile(_ sessions: [Session], now: Date) -> [Session] {
        let active = Set(sessions.filter { $0.state != .idle }.map(\.id))
        writerChecks = writerChecks.filter { active.contains($0.key) }
        missingWriters = missingWriters.filter { active.contains($0.key) }
        return sessions.compactMap { input in
            var session = input
            guard input.state != .idle, UUID(uuidString: input.id) != nil else { return session }
            let lock = locations.codex.appendingPathComponent("thread-writer-locks/\(input.id).lock")
            if writerChecks[input.id]?.turn != input.turn {
                writerChecks[input.id] = nil
                missingWriters[input.id] = nil
            }
            let prior = writerChecks[input.id]
            if let prior, now.timeIntervalSince(prior.checked) < 15 {
                session.pid = prior.owner
            } else {
                guard FileManager.default.fileExists(atPath: lock.path) || prior != nil else { return session }
                var owners = [pid_t](repeating: 0, count: 8)
                let count = proc_listpidspath(UInt32(PROC_UID_ONLY), getuid(), lock.path,
                    UInt32(PROC_LISTPIDSPATH_EXCLUDE_EVTONLY), &owners, 32)
                guard count >= 0 else { return session }
                session.pid = count > 0 ? owners.first : nil
                writerChecks[input.id] = (input.turn, now, session.pid)
            }
            if session.pid != nil {
                missingWriters[input.id] = nil
            } else {
                let since = missingWriters[input.id] ?? now
                missingWriters[input.id] = since
                if now.timeIntervalSince(since) >= 30 { return nil }
            }
            return session
        }
    }

    static func indexed(root: URL, now: Date, index: SessionIndex? = nil,
                        reader: RolloutReader = RolloutReader(),
                        onLog: (String) -> Void = { _ in }) -> [Session]? {
        guard let index = index ?? SessionIndex.discover(in: root) else { return nil }
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(index.history.path, &db,
                              SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return nil }
        sqlite3_busy_timeout(db, 150)
        var attach: OpaquePointer?
        defer { sqlite3_finalize(attach) }
        guard sqlite3_prepare_v2(db, "ATTACH DATABASE ? AS catalog", -1, &attach, nil) == SQLITE_OK else { return nil }
        let path = index.catalog.path
        guard FileManager.default.fileExists(atPath: path),
              path.withCString({ ptr in
                  sqlite3_bind_text(attach, 1, ptr, -1, nil)
                  return sqlite3_step(attach)
              }) == SQLITE_DONE else { return nil }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        // A crashed writer can leave inProgress behind. Only consider the
        // latest turn per local thread, with a bounded recovery horizon.
        // Older catalogs may have neither named threads nor project assignments.
        func supports(_ query: String) -> Bool {
            var probe: OpaquePointer?
            defer { sqlite3_finalize(probe) }
            return sqlite3_prepare_v2(db, query, -1, &probe, nil) == SQLITE_OK
        }
        let name = supports("SELECT name FROM catalog.threads") ? "t.name" : "NULL"
        let hasProjects = supports("SELECT p.name FROM catalog.projects p JOIN catalog.threads t ON t.project_id=p.id")
        // The catalog can contain a named project chat before a first turn
        // exists. Join from threads and resolve unassigned roots by exact path.
        let hasRoots = supports("SELECT r.path, p.name FROM catalog.project_roots r JOIN catalog.projects p ON p.id=r.project_id")
        let explicit = hasProjects ? "NULLIF(p.name, '')" : "NULL"
        let inferred = hasRoots ? """
            (SELECT CASE WHEN COUNT(*) = 1 THEN MAX(project.name) END
             FROM catalog.project_roots root JOIN catalog.projects project ON project.id=root.project_id
             WHERE root.path=t.cwd)
            """ : "NULL"
        let created = supports("SELECT created_at FROM catalog.threads") ? "t.created_at" : "0"
        let updated = supports("SELECT updated_at FROM catalog.threads") ? "t.updated_at" : created
        let sql = """
        SELECT t.id, t.cwd, t.source, u.status, u.turn_id,
               MAX(COALESCE(u.completed_at, u.started_at, 0), COALESCE(\(created), 0),
                   COALESCE(\(updated), 0)) AS activity, t.rollout_path,
               COALESCE(\(explicit), \(inferred)), \(name), COALESCE(u.completed_at, u.started_at, 0)
        FROM catalog.threads t
        LEFT JOIN thread_turns u ON t.id=u.thread_id
          AND u.rollout_ordinal=(SELECT MAX(v.rollout_ordinal) FROM thread_turns v WHERE v.thread_id=t.id)
        \(hasProjects ? "LEFT JOIN catalog.projects p ON p.id=t.project_id" : "")
        WHERE t.archived=0 AND t.source IN ('cli','vscode','exec')
          AND activity >= ?
        ORDER BY activity DESC, t.id DESC
        """
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        let cutoff = Int64(now.timeIntervalSince1970) - 86400
        sqlite3_bind_int64(statement, 1, cutoff)
        func text(_ index: Int32) -> String {
            sqlite3_column_text(statement, index).map { String(cString: $0) } ?? ""
        }
        var seen = Set<String>()
        var sessions: [Session] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_DONE: return sessions
            case SQLITE_ROW:
                guard seen.insert(text(0)).inserted else { continue }
                let status = text(3)
                let busy = status == "inProgress" || status == "waiting"
                let turn = sqlite3_column_type(statement, 4) == SQLITE_NULL ? nil : text(4)
                var session = Session(
                    id: text(0), agent: .codex, project: URL(fileURLWithPath: text(1)).lastPathComponent,
                    cli: text(2) != "vscode", state: status == "waiting" ? .waiting : busy ? .working : .idle,
                    turn: turn, interrupted: turn != nil && status != "completed",
                    projectName: text(7), sessionName: text(8), lastActivity: sqlite3_column_double(statement, 5)
                )
                let path = text(6)
                let file = URL(fileURLWithPath: path).standardizedFileURL
                if file.path.hasPrefix(root.appendingPathComponent("sessions").path + "/") {
                    onLog(file.path)
                    if let event = reader.latest(file) {
                        // A resumed thread can switch logs while history still describes
                        // the interrupted turn. Catalog edits are not turn timestamps.
                        let indexedTime = sqlite3_column_double(statement, 9)
                        let endedCurrent = busy && event.state == .idle && event.turn == turn
                        if let id = event.turn, let time = event.time,
                           endedCurrent ? time >= indexedTime : (id != turn && time > indexedTime) {
                            session.turn = id
                            session.state = event.state
                            session.interrupted = event.interrupted
                            session.lastActivity = max(session.lastActivity, time)
                        } else if busy, event.state == .waiting, event.turn == nil || event.turn == turn {
                            session.state = .waiting
                        }
                    }
                }
                sessions.append(session)
            default: return nil
            }
        }
    }

    static func tailState(_ file: URL) -> RolloutReader.Event? {
        RolloutReader().latest(file)
    }

    static func lastEvent(in data: Data, previous: RolloutReader.Event? = nil) -> RolloutReader.Event? {
        // Tool outputs can lack a turn ID. Keep their state while looking back
        // for the turn that produced them, including across incremental reads.
        var pending: AgentState?
        for line in data.split(separator: 10).reversed() {
            guard let entry = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let payload = entry["payload"] as? [String: Any] else { continue }
            let turn = payload["turn_id"] as? String
            let state: AgentState
            let type = payload["type"] as? String
            switch type {
            case "task_started", "turn_started": state = .working
            case "item_completed" where entry["type"] as? String == "event_msg" && turn != nil:
                // Long turns can outgrow the tail window before the first scan.
                if previous?.turn == turn && previous?.state == .idle { return previous }
                state = .working
            case "task_complete", "turn_complete", "turn_aborted", "turn_failed": state = .idle
            case "request_user_input", "exec_approval_request", "apply_patch_approval_request": state = .waiting
            case "function_call" where payload["name"] as? String == "request_user_input": state = .waiting
            case "function_call_output", "custom_tool_call_output": state = .working
            default: continue
            }
            if turn == nil && state != .idle {
                pending = pending ?? state
                continue
            }
            // Older systems require the precision to match the input exactly.
            let time = (entry["timestamp"] as? String).flatMap { stamp in
                let date = (try? Date(stamp, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
                    ?? (try? Date(stamp, strategy: .iso8601))
                return date?.timeIntervalSince1970
            }
            return (state == .idle ? state : pending ?? state, type == "turn_aborted" || type == "turn_failed", turn, time)
        }
        if let pending, previous?.state != .idle { return (pending, false, previous?.turn, previous?.time) }
        return previous
    }

    static func logFolders(root: URL, now: Date) -> [URL] {
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.dateFormat = "yyyy/MM/dd"
        return [now, now.addingTimeInterval(-86400)].map { root.appendingPathComponent("sessions/" + date.string(from: $0)) }
    }

    private func rollouts(root: URL, now: Date) -> [Session] {
        // A resumed thread can have several files. Resolve it once before
        // writer checks, notifications and the panel consume the snapshot.
        var latest: [String: Session] = [:]
        for folder in Self.logFolders(root: root, now: now) {
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for file in files.sorted(by: { $0.path < $1.path }) {
                guard file.pathExtension == "jsonl",
                      let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                      now.timeIntervalSince(modified) < 86400,
                      var session = reader.session(file) else { continue }
                if session.lastActivity == 0 { session.lastActivity = modified.timeIntervalSince1970 }
                if let prior = latest[session.id], prior.lastActivity >= session.lastActivity { continue }
                latest[session.id] = session
            }
        }
        return Array(latest.values)
    }
}
