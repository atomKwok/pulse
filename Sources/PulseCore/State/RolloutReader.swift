import Foundation

/// Confined to SessionMonitor. Retain only the cursor and parsed session
/// metadata. Re-read an incomplete final line on the next append.
final class RolloutReader {
    typealias Event = (state: AgentState, interrupted: Bool, turn: String?, time: TimeInterval?)
    private struct Cursor {
        let inode: ino_t
        let length: Int
        let modified: timespec
        let offset: Int
        let event: Event?
        var header: Session?
    }

    private var cursors: [URL: Cursor] = [:]
    private(set) var bytesRead = 0

    func latest(_ url: URL) -> Event? {
        var attrs = stat()
        guard lstat(url.path, &attrs) == 0, (attrs.st_mode & S_IFMT) == S_IFREG else { return nil }
        let end = Int(attrs.st_size)
        let time = attrs.st_mtimespec
        var prior = cursors[url]
        if let old = prior {
            if old.inode != attrs.st_ino || end < old.length {
                prior = nil
            } else if end == old.length {
                if time.tv_sec == old.modified.tv_sec && time.tv_nsec == old.modified.tv_nsec { return old.event }
                prior = nil
            }
        }
        if prior == nil { cursors[url] = nil }
        guard end > 0 else { return nil }
        let offset = max(prior?.offset ?? 0, end - 131072)
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: UInt64(offset))) != nil,
              let data = try? handle.read(upToCount: end - offset) else { return prior?.event }
        bytesRead += data.count
        let event = SessionMonitor.lastEvent(in: data, previous: prior?.event)
        let next = offset + (data.lastIndex(of: 10).map { $0 + 1 } ?? 0)
        if cursors.count >= 256 && cursors[url] == nil { cursors.removeAll(keepingCapacity: true) }
        cursors[url] = Cursor(inode: attrs.st_ino, length: offset + data.count, modified: time,
                              offset: next, event: event, header: prior?.header)
        return event
    }

    func session(_ url: URL) -> Session? {
        guard let event = latest(url) else { return nil }
        if cursors[url]?.header == nil {
            guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? handle.close() }
            guard let data = try? handle.read(upToCount: 262144), let first = data.split(separator: 10).first,
                  let header = try? JSONSerialization.jsonObject(with: first) as? [String: Any],
                  let meta = header["payload"] as? [String: Any], let source = meta["source"] as? String,
                  ["cli", "exec", "vscode"].contains(source),
                  let id = meta["id"] as? String, let cwd = meta["cwd"] as? String else { return nil }
            cursors[url]?.header = Session(id: id, agent: .codex, project: URL(fileURLWithPath: cwd).lastPathComponent,
                cli: source == "cli" || source == "exec", state: .idle,
                projectName: meta["project_name"] as? String, sessionName: meta["name"] as? String)
        }
        guard var session = cursors[url]?.header else { return nil }
        session.lastActivity = event.time ?? 0
        session.state = event.state
        session.turn = event.turn ?? session.turn
        session.interrupted = event.interrupted
        cursors[url]?.header = session
        return session
    }
}
