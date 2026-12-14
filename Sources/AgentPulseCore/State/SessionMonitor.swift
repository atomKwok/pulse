import Foundation
import SQLite3

/// Only session metadata crosses into the UI. The actor serializes reads,
/// including fallback reads on versions without the history index.
actor SessionMonitor {
    private let locations: SessionLocations
    private var index: SessionIndex?
    private var discoverAfter = Date.distantPast
    private var previousStamp: [Date?] = []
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
                           cli: entrypoint != "claude-desktop", pid: pid, state: state, projectName: projectName, sessionName: name)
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
        paths.formUnion(index?.paths ?? [])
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

    func codex(now: Date = Date()) -> [Session]? {
        let root = locations.codex
        if now >= discoverAfter {
            let found = SessionIndex.discover(in: root)
            if found != index { previousStamp = [] }
            index = found
            discoverAfter = now.addingTimeInterval(found == nil ? 10 : 60)
        }
        if let index {
            let stamp = index.paths.map { path in
                (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            }
            guard stamp != previousStamp || now.timeIntervalSince(lastScan) > 30 else { return nil }
            if let rows = Self.indexed(root: root, now: now, index: index) {
                previousStamp = rows.isEmpty ? [] : stamp
                lastScan = now
                indexedSource = true
                disconnected.remove(.codex)
                return reconcile(rows.isEmpty ? Self.rollouts(root: root, now: now) : rows, now: now)
            }
            if !previousStamp.isEmpty && now.timeIntervalSince(lastScan) < 60 { return nil }
            previousStamp = []
        }
        indexedSource = false
        let rows = Self.rollouts(root: root, now: now)
        if rows.isEmpty { disconnected.insert(.codex) } else { disconnected.remove(.codex) }
        return reconcile(rows, now: now)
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

    static func indexed(root: URL, now: Date, index: SessionIndex? = nil) -> [Session]? {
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
        let sql = """
        SELECT t.id, t.cwd, t.source, u.status, u.turn_id, coalesce(u.completed_at,u.started_at), t.rollout_path,
               \(hasProjects ? "p.name" : "NULL"), \(name)
        FROM thread_turns u JOIN catalog.threads t ON t.id=u.thread_id
        \(hasProjects ? "LEFT JOIN catalog.projects p ON p.id=t.project_id" : "")
        WHERE t.archived=0 AND t.source IN ('cli','vscode','exec')
          AND (u.started_at >= ? OR u.completed_at >= ?)
        ORDER BY u.started_at DESC, u.rollout_ordinal DESC
        """
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        let cutoff = Int64(now.timeIntervalSince1970) - 86400
        sqlite3_bind_int64(statement, 1, cutoff)
        sqlite3_bind_int64(statement, 2, cutoff)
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
                guard busy || now.timeIntervalSince1970 - Double(sqlite3_column_int64(statement, 5)) < 3600
                        || sessions.count < 6 else { continue }
                var session = Session(id: text(0), agent: .codex, project: URL(fileURLWithPath: text(1)).lastPathComponent,
                                      cli: text(2) != "vscode", state: status == "waiting" ? .waiting : busy ? .working : .idle, turn: text(4),
                                      interrupted: status != "completed", projectName: text(7), sessionName: text(8))
                let path = text(6)
                if busy, path.hasPrefix(root.appendingPathComponent("sessions").path + "/"),
                   let state = tailState(URL(fileURLWithPath: path)), state.state == .waiting {
                    session.state = .waiting
                }
                sessions.append(session)
            default: return nil
            }
        }
    }

    static func tailState(_ file: URL) -> (state: AgentState, interrupted: Bool, turn: String?)? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd(),
              (try? handle.seek(toOffset: end > 131072 ? end - 131072 : 0)) != nil,
              let data = try? handle.read(upToCount: 131072) else { return nil }
        for line in data.split(separator: 10).reversed() {
            guard let entry = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let payload = entry["payload"] as? [String: Any] else { continue }
            let turn = payload["turn_id"] as? String
            switch payload["type"] as? String {
            case "task_started", "turn_started": return (.working, false, turn)
            case "task_complete", "turn_complete": return (.idle, false, turn)
            case "turn_aborted", "turn_failed": return (.idle, true, turn)
            case "request_user_input", "exec_approval_request", "apply_patch_approval_request": return (.waiting, false, turn)
            case "function_call" where payload["name"] as? String == "request_user_input": return (.waiting, false, turn)
            case "function_call_output", "custom_tool_call_output": return (.working, false, turn)
            default: continue
            }
        }
        return nil
    }

    static func logFolders(root: URL, now: Date) -> [URL] {
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.dateFormat = "yyyy/MM/dd"
        return [now, now.addingTimeInterval(-86400)].map { root.appendingPathComponent("sessions/" + date.string(from: $0)) }
    }

    static func rollouts(root: URL, now: Date) -> [Session] {
        logFolders(root: root, now: now).flatMap { folder -> [Session] in
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            return files.compactMap { file in
                guard file.pathExtension == "jsonl",
                      let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                      now.timeIntervalSince(modified) < 86400,
                      let handle = try? FileHandle(forReadingFrom: file) else { return nil }
                defer { try? handle.close() }
                guard let data = try? handle.read(upToCount: 262144), let first = data.split(separator: 10).first,
                      let header = try? JSONSerialization.jsonObject(with: first) as? [String: Any],
                      let meta = header["payload"] as? [String: Any], let source = meta["source"] as? String,
                      let id = meta["id"] as? String, let cwd = meta["cwd"] as? String,
                      let latest = tailState(file) else { return nil }
                return Session(id: id, agent: .codex, project: URL(fileURLWithPath: cwd).lastPathComponent,
                               cli: source == "cli" || source == "exec", state: latest.state,
                               turn: latest.turn, interrupted: latest.interrupted,
                               projectName: meta["project_name"] as? String, sessionName: meta["name"] as? String)
            }
        }
    }
}
