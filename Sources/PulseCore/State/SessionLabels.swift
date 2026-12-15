import Foundation
import SQLite3

/// Use the same optional metadata columns whether history is readable or locked.
struct CatalogLabels {
    let project: String
    let name: String
    let join: String

    init(schema: String, supports: (String) -> Bool) {
        name = supports("SELECT name FROM \(schema).threads") ? "t.name" : "NULL"
        let hasProjects = supports("SELECT p.name FROM \(schema).projects p JOIN \(schema).threads t ON t.project_id=p.id")
        // The catalog can contain a named project chat before a first turn
        // exists. Join from threads and resolve unassigned roots by exact path.
        let hasRoots = supports("SELECT r.path, p.name FROM \(schema).project_roots r JOIN \(schema).projects p ON p.id=r.project_id")
        let explicit = hasProjects ? "NULLIF(p.name, '')" : "NULL"
        let inferred = hasRoots ? """
            (SELECT CASE WHEN COUNT(*) = 1 THEN MAX(project.name) END
             FROM \(schema).project_roots root JOIN \(schema).projects project ON project.id=root.project_id
             WHERE root.path=t.cwd)
            """ : "NULL"
        project = "COALESCE(\(explicit), \(inferred))"
        join = hasProjects ? "LEFT JOIN \(schema).projects p ON p.id=t.project_id" : ""
    }
}

struct SessionLabels {
    let file: URL
    private var namesStamp: Date?
    private var threadNames: [String: String] = [:]

    init(root: URL) {
        file = root.appendingPathComponent("session_index.jsonl")
    }

    // Query only IDs already discovered in logs. A busy or missing catalog
    // must not prevent activity or the independent thread-name lookup.
    private func fromCatalog(_ rows: [Session], at url: URL) -> [Session] {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return rows }
        let columns = CatalogLabels(schema: "main") { sql in
            var probe: OpaquePointer?
            defer { sqlite3_finalize(probe) }
            return sqlite3_prepare_v2(db, sql, -1, &probe, nil) == SQLITE_OK
        }
        let sql = """
        SELECT t.archived, \(columns.project), \(columns.name)
        FROM threads t \(columns.join) WHERE t.id=?
        """
        var query: OpaquePointer?
        defer { sqlite3_finalize(query) }
        guard sqlite3_prepare_v2(db, sql, -1, &query, nil) == SQLITE_OK else { return rows }
        return rows.compactMap { row in
            row.id.withCString { id -> Session? in
                defer {
                    sqlite3_reset(query)
                    sqlite3_clear_bindings(query)
                }
                guard sqlite3_bind_text(query, 1, id, -1, nil) == SQLITE_OK,
                      sqlite3_step(query) == SQLITE_ROW else { return row }
                guard sqlite3_column_int(query, 0) == 0 else { return nil }
                var session = row
                if let project = sqlite3_column_text(query, 1) { session.projectName = String(cString: project) }
                if let name = sqlite3_column_text(query, 2) { session.sessionName = String(cString: name) }
                return session
            }
        }
    }

    // Log headers often predate the first thread name. The separate name
    // index remains available during history rebuilds and database contention.
    mutating func named(_ input: [Session], catalog: URL? = nil) -> [Session] {
        guard !input.isEmpty else { return [] }
        let rows = catalog.map { fromCatalog(input, at: $0) } ?? input
        guard rows.contains(where: { $0.displayName == nil }),
              let attrs = try? self.file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]),
              attrs.isRegularFile == true, attrs.isSymbolicLink != true,
              let stamp = attrs.contentModificationDate else { return rows }
        if stamp != namesStamp {
            struct Record: Decodable {
                let id: String
                let thread_name: String
            }
            guard let file = try? FileHandle(forReadingFrom: self.file) else { return rows }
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
}
