import Foundation
import SQLite3

struct SessionLocations: Sendable {
    let claude: URL
    let codex: URL
    let gemini: URL
    let antigravityRoots: [URL]
    let profile: URL
    let customProfile: Bool

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
         environment: [String: String] = ProcessInfo.processInfo.environment) {
        func configured(_ key: String) -> URL? {
            guard let path = environment[key], path.hasPrefix("/") else { return nil }
            return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        }
        let custom = configured("CLAUDE_CONFIG_DIR")
        claude = custom ?? home.appendingPathComponent(".claude")
        codex = configured("CODEX_HOME") ?? home.appendingPathComponent(".codex")
        let customGemini = configured("GEMINI_CLI_HOME")
        if let customGemini {
            gemini = customGemini.lastPathComponent == ".gemini"
                ? customGemini
                : customGemini.appendingPathComponent(".gemini")
        } else {
            gemini = home.appendingPathComponent(".gemini")
        }
        if customGemini != nil {
            antigravityRoots = [
                gemini.appendingPathComponent("antigravity"),
                gemini.appendingPathComponent("antigravity-cli"),
            ]
        } else {
            antigravityRoots = [
                gemini.appendingPathComponent("antigravity"),
                gemini.appendingPathComponent("antigravity-cli"),
                home.appendingPathComponent("Library/Application Support/orca/agy-sessions"),
            ]
        }
        profile = (custom ?? home).appendingPathComponent(".claude.json")
        customProfile = custom != nil
    }
}

struct SessionIndex: Sendable, Equatable {
    let history: URL?
    let catalog: URL

    var paths: [String] { [history, catalog].compactMap { $0 }.flatMap { [$0.path, $0.path + "-wal"] } }

    static func discover(in root: URL) -> Self? {
        guard let entries = try? FileManager.default.contentsOfDirectory(at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return nil }

        func compatible(_ prefix: String, _ columns: String) -> URL? {
            let candidates: [(Int, URL)] = entries.compactMap { file in
                let name = file.deletingPathExtension().lastPathComponent
                guard file.pathExtension == "sqlite", name.hasPrefix(prefix),
                      let version = Int(name.dropFirst(prefix.count)), version >= 0,
                      let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                      values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
                return (version, file)
            }
            for (_, file) in candidates.sorted(by: { $0.0 > $1.0 }) {
                var db: OpaquePointer?
                var probe: OpaquePointer?
                defer { sqlite3_finalize(probe); sqlite3_close(db) }
                guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { continue }
                if sqlite3_prepare_v2(db, "SELECT " + columns + " LIMIT 0", -1, &probe, nil) == SQLITE_OK {
                    return file
                }
            }
            return nil
        }
        let history = compatible("thread_history_", "thread_id, status, turn_id, started_at, completed_at, rollout_ordinal FROM thread_turns")
        guard let catalog = compatible("state_", "id, cwd, source, archived, rollout_path FROM threads") else { return nil }
        return SessionIndex(history: history, catalog: catalog)
    }
}
