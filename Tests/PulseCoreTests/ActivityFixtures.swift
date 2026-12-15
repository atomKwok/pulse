import Foundation
import SQLite3
import SwiftUI
@testable import PulseCore

enum ActivityFixtures {
    static func indexed(named: Bool = false, newChats: Bool = false) throws -> [Session]? {
        let folder = try makeIndex(named: named, newChats: newChats)
        defer { try? FileManager.default.removeItem(at: folder) }
        return SessionMonitor.indexed(root: folder, now: Date())
    }

    private static func makeIndex(named: Bool, newChats: Bool, rolloutThread: String? = nil) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func create(_ name: String, _ sql: String) {
            var db: OpaquePointer?
            defer { sqlite3_close(db) }
            sqlite3_open(folder.appendingPathComponent(name).path, &db)
            sqlite3_exec(db, sql, nil, nil, nil)
        }
        let metadata = named ? """
        ALTER TABLE threads ADD COLUMN project_id;
        ALTER TABLE threads ADD COLUMN name;
        CREATE TABLE projects(id, name);
        INSERT INTO projects VALUES('a','Snowcap');
        UPDATE threads SET project_id='a', cwd='/tmp/Repo', name='Build' WHERE id='two';
        UPDATE threads SET name='Review' WHERE id='one';
        """ : ""
        create("state_5.sqlite", """
        CREATE TABLE threads(id, cwd, source, archived, rollout_path);
        INSERT INTO threads VALUES('one','/tmp/one','cli',0,''), ('two','/tmp/two','vscode',0,'');
        \(metadata)
        """)
        if let rolloutThread {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent("sessions"), withIntermediateDirectories: true)
            create("state_5.sqlite", """
            UPDATE threads SET rollout_path='\(folder.path)/sessions/current.jsonl' WHERE id='\(rolloutThread)';
            """)
        }
        if newChats {
            create("state_5.sqlite", """
            ALTER TABLE threads ADD COLUMN created_at INTEGER;
            ALTER TABLE threads ADD COLUMN updated_at INTEGER;
            CREATE TABLE project_roots(project_id, path);
            INSERT INTO project_roots VALUES('a','/tmp/Repo');
            INSERT INTO threads(id,cwd,source,archived,created_at) VALUES
                ('new','/tmp/Repo','vscode',0,unixepoch()),
                ('archived','/tmp/Repo','vscode',1,unixepoch()),
                ('old','/tmp/Repo','vscode',0,unixepoch()-90000);
            """)
        }
        create("thread_history_1.sqlite", """
        CREATE TABLE thread_turns(thread_id, turn_id, status, started_at, completed_at, rollout_ordinal);
        INSERT INTO thread_turns VALUES('one','a','completed',unixepoch(),unixepoch(),1),
           ('one','b','inProgress',unixepoch(),NULL,2), ('two','c','interrupted',unixepoch(),unixepoch(),1);
        """)
        try FileManager.default.moveItem(at: folder.appendingPathComponent("state_5.sqlite"),
                                         to: folder.appendingPathComponent("state_12.sqlite"))
        create("state_13.sqlite", "CREATE TABLE threads(id)")
        try FileManager.default.moveItem(at: folder.appendingPathComponent("thread_history_1.sqlite"),
                                         to: folder.appendingPathComponent("thread_history_10.sqlite"))
        return folder
    }

    static func resumedTurn(longTurn: Bool) async throws -> (Session?, Bool, Session?, Session?) {
        let root = try ActivityFixtures.makeIndex(named: true, newChats: false, rolloutThread: "two")
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("sessions/current.jsonl")
        let monitor = SessionMonitor(locations: SessionLocations(environment: ["CODEX_HOME": root.path]))
        let now = Date()
        func event(_ type: String, turn: String, seconds: Double) -> Data {
            let date = now.addingTimeInterval(seconds).ISO8601Format(.init(includingFractionalSeconds: true))
            let line = #"{"timestamp":"\#(date)","type":"event_msg","payload":{"type":"\#(type)","turn_id":"\#(turn)"}}"#
            return Data((line + "\n").utf8)
        }
        try event("task_started", turn: "old", seconds: -60).write(to: file)
        let initial = await monitor.codex(now: now)
        let watched = await monitor.watchedPaths(for: [.codex]).contains(file.path)
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: event("task_started", turn: "next", seconds: 2))
        if longTurn {
            try handle.write(contentsOf: Data(repeating: 10, count: 140_000))
            try handle.write(contentsOf: event("item_completed", turn: "next", seconds: 3))
        }
        try handle.write(contentsOf: Data((#"{"payload":{"type":"custom_tool_call_output"}}"# + "\n").utf8))
        let resumed = await monitor.codex(now: now.addingTimeInterval(3))
        try handle.write(contentsOf: event("task_complete", turn: "next", seconds: 4))
        let finished = await monitor.codex(now: now.addingTimeInterval(5))
        return (initial?.first { $0.id == "two" }, watched, resumed?.first { $0.id == "two" },
                finished?.first { $0.id == "two" })
    }

    static func terminalEvent(_ type: String) throws -> Session? {
        let root = try makeIndex(named: false, newChats: false, rolloutThread: "one")
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("sessions/current.jsonl")
        let date = Date().addingTimeInterval(2).ISO8601Format()
        let line = #"{"timestamp":"\#(date)","payload":{"type":"\#(type)","turn_id":"b"}}"#
        try Data(line.utf8).write(to: file)
        return SessionMonitor.indexed(root: root, now: Date())?.first { $0.id == "one" }
    }

    static func duplicateLogs(newestFirst: Bool) async throws -> [Session]? {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date()
        let folder = SessionMonitor.logFolders(root: root, now: now)[0]
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let header = #"{"payload":{"id":"thread","cwd":"/tmp/project","source":"vscode"}}"#
        for (index, type) in ["task_complete", "task_started"].enumerated() {
            let date = now.addingTimeInterval(Double(index - 1)).ISO8601Format()
            let line = #"{"timestamp":"\#(date)","payload":{"type":"\#(type)","turn_id":"\#(index)"}}"#
            let name = newestFirst ? 1 - index : index
            try Data((header + "\n" + line).utf8).write(to: folder.appendingPathComponent("\(name).jsonl"))
        }
        let monitor = SessionMonitor(locations: SessionLocations(environment: ["CODEX_HOME": root.path]))
        return await monitor.codex(now: now)
    }

    static func fallbackLabels() async throws -> [String?] {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date()
        let folder = SessionMonitor.logFolders(root: root, now: now)[0]
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let log = """
        {"payload":{"id":"one","cwd":"/tmp/Repo","source":"vscode"}}
        {"payload":{"type":"task_started","turn_id":"a"}}
        """
        try Data(log.utf8).write(to: folder.appendingPathComponent("log.jsonl"))
        let monitor = SessionMonitor(locations: SessionLocations(environment: ["CODEX_HOME": root.path]))
        let first = await monitor.codex(now: now)
        let names = """
        {"id":"one","thread_name":"Old"}
        {"id":"two","thread_name":"Other"}
        {"id":"one","thread_name":"Build dashboard"}
        {"id":
        """
        try Data(names.utf8).write(to: root.appendingPathComponent("session_index.jsonl"))
        let second = await monitor.codex(now: now)
        return [first?.first?.rowLabel, second?.first?.rowLabel]
    }

    static func forcedScan() async throws -> Bool {
        let folder = try makeIndex(named: true, newChats: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let monitor = SessionMonitor(locations: SessionLocations(environment: ["CODEX_HOME": folder.path]))
        let first = await monitor.codex()
        let skipped = await monitor.codex()
        let reopened = await monitor.codex(force: true)
        return first?.count == 3 && skipped == nil && reopened == first
    }

    static func claude(_ status: String) throws -> Session {
        let json = #"{"pid":42,"sessionId":"s","cwd":"/tmp/project","entrypoint":"cli","name":"Review","status":"\#(status)"}"#
        return try JSONDecoder().decode(SessionMonitor.ClaudeRecord.self, from: Data(json.utf8)).session
    }

    static func history(age: Double) -> AgentUsageSnapshot? {
        ClaudeAccountUsage.desktop(["version": 2, "samples": [
            ["t": Date().addingTimeInterval(-age).timeIntervalSince1970 * 1000, "org": "example", "u": ["sd": 34.0]]
        ]], org: "example", plan: "Pro")
    }

    static func tail(_ type: String) throws -> RolloutReader.Event? {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let line = #"{"type":"event_msg","payload":{"type":"\#(type)","turn_id":"a"}}"#
        try Data((line + "\n{").utf8).write(to: file)
        return SessionMonitor.tailState(file)
    }

    static func live() async -> Bool {
        guard ProcessInfo.processInfo.environment["PULSE_LOCAL_CHECK"] == "1" else { return true }
        let monitor = SessionMonitor()
        let claude = await monitor.claude()
        let codex = await monitor.codex()
        print("Local check: \(claude.count) visible, \(codex?.count ?? 0) indexed")
        let usage = await CodexUsageProbe().fetch()
        print("Reported windows: " + usage.windows.map(\.id).joined(separator: ", ") + ". Plan present: " + String(usage.detail?.isEmpty == false))
        if ProcessInfo.processInfo.environment["PULSE_CHECK_USAGE"] == "1" {
            let other = await ClaudeAccountUsage().fetch(trigger: .automatic)
            print("Plan windows returned: \(other.windows.count)")
            for snapshot in [usage, other] {
                print(SafeDiagnostics.summary(snapshot, activity: nil, success: nil))
            }
            let first = await CodexUsageProbe().fetchHistory()
            let second = await ClaudeAccountUsage().fetchHistory()
            print("Local totals present for both providers: " + String(first != nil && second != nil))
            print("Signed-out hint visible: " + String(other.fiveHour.message?.hasPrefix("Sign in to") == true))
        }
        return codex?.contains { $0.state == .working } == true
    }
}

extension ActivityFixtures {
    @MainActor static func render() async throws -> Bool {
        let defaults = UsageStoreFixtures.ephemeralDefaults()
        let store = AgentStatusStore()
        store.update(.claude, sessions: [
            Session(id: "1", agent: .claude, project: "demo", cli: true, state: .working),
            Session(id: "2", agent: .claude, project: "demo", cli: false, state: .idle)
        ]) { _, _ in }
        var claude = UsageStoreFixtures.usage(.claude, fiveHour: 40, weekly: 25, detail: "Max")
        claude.additional = [UsageWindow(kind: .opus, usedPercentage: 45, resetsAt: nil, message: nil)]
        var codex = UsageStoreFixtures.usage(.codex, fiveHour: 0, weekly: 68, detail: "Pro")
        codex.fiveHour.usedPercentage = nil
        var first = TokenHistory(), second = TokenHistory()
        for age in 0..<TokenHistory.days where age % 5 != 2 {
            let scale = (age * 13 % 17 + 1) * (age < 6 ? 7 : 1)
            let project = ["Snowcap", "Repo", "repo-market"][age % 3]
            let a = LocalTokenUsage(input: 600_000, output: 45_000, cacheRead: scale * 350_000)
            first.include(a.priced(model: "claude-opus-5-5"), daysAgo: age, model: "claude-opus-5-5", project: project)
            let b = LocalTokenUsage(input: 240_000, output: 15_000, cacheRead: scale * 850_000)
            let model = age % 3 == 0 ? "gpt-6.2-sol" : "gpt-6.3-astra"
            second.include(b.priced(model: model), daysAgo: age, model: model, project: project)
        }
        claude.tokenHistory = first
        codex.tokenHistory = second
        let (usage, _, _) = UsageStoreFixtures.makeStore(claude: [claude], codex: [codex])
        await usage.refresh()
        let panel = AgentStatusPanel(store: store, usageStore: usage,
            appearance: AppearanceSettings(defaults: defaults), activeAgentSettings: ActiveAgentSettings(defaults: defaults),
            appLauncher: AgentAppLauncher(), openSettings: {}, resize: {}, dismiss: {}, refreshAll: {})
        let dark = ProcessInfo.processInfo.environment["PULSE_DARK"] != nil
        let renderer = ImageRenderer(content: panel.background(dark ? Color(white: 0.115) : Color.white)
            .environment(\.colorScheme, dark ? .dark : .light))
        renderer.scale = 2
        guard let image = renderer.cgImage else { return false }
        if let file = ProcessInfo.processInfo.environment["PULSE_PREVIEW"] {
            let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            try png?.write(to: URL(fileURLWithPath: file))
        }
        return image.width == Int(AgentStatusPanel.width * 2) && image.height < 1900 && image.height > 1000
    }
}

extension ActivityFixtures {
    @MainActor static func stableDisclosureHeights() -> Bool {
        for agent in AgentKind.allCases {
            guard PulseImages.symbol(for: agent) != nil else { return false }
            let sessions = (0..<6).map {
                Session(id: String($0), agent: agent, project: "Repo", cli: false,
                        state: .idle, projectName: "Snowcap")
            }
            func row(_ expanded: Bool) -> some View {
                AgentStatusRow(snapshot: AgentStatusSnapshot(agent: agent, sessions: sessions),
                               usage: UsageStoreFixtures.usage(agent, fiveHour: 0, weekly: 40),
                               availability: .available, accent: RGBColor.default(for: agent).color,
                               isAppUnavailable: false, openApp: {},
                               expanded: .constant(expanded), limits: .constant(false))
                    .frame(width: 328)
            }
            let host = NSHostingController(rootView: row(false))
            host.sizingOptions = []
            let proposed = NSSize(width: 328, height: 10000)
            let initial = host.sizeThatFits(in: proposed).height
            for _ in 0..<5 {
                host.rootView = row(true)
                guard host.sizeThatFits(in: proposed).height > initial else { return false }
                host.rootView = row(false)
                guard host.sizeThatFits(in: proposed).height == initial else { return false }
            }
        }
        return true
    }
}

extension ActivityFixtures {
    static func checkWriterRecovery() async throws -> Bool {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dir = root.appendingPathComponent("thread-writer-locks")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID().uuidString
        let lock = dir.appendingPathComponent(id + ".lock")
        try Data().write(to: lock)
        let writer = try FileHandle(forWritingTo: lock)
        let monitor = SessionMonitor(locations: SessionLocations(environment: ["CODEX_HOME": root.path]))
        let row = Session(id: id, agent: .codex, project: "demo", cli: true, state: .working)
        let now = Date()
        let live = await monitor.reconcile([row], now: now)
        try writer.close()
        let grace = await monitor.reconcile([row], now: now.addingTimeInterval(20))
        let gone = await monitor.reconcile([row], now: now.addingTimeInterval(51))
        var resumed = row
        resumed.turn = "next"
        let restarted = await monitor.reconcile([resumed], now: now.addingTimeInterval(52))
        return live.first?.pid == getpid() && grace.count == 1 && gone.isEmpty && restarted.count == 1
    }
}

extension ActivityFixtures {
    static func incrementalReads() throws -> Bool {
        let reader = RolloutReader()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let start = #"{"payload":{"type":"task_started"}}"# + "\n"
        let stop = #"{"payload":{"type":"task_complete"}}"# + "\n"
        try Data(start.utf8).write(to: url)
        guard reader.latest(url)?.state == .working else { return false }
        let bytes = reader.bytesRead
        guard reader.latest(url)?.state == .working, reader.bytesRead == bytes else { return false }
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(stop.prefix(12).utf8))
        guard reader.latest(url)?.state == .working else { return false }
        try handle.write(contentsOf: Data(stop.dropFirst(12).utf8))
        try handle.close()
        guard reader.latest(url)?.state == .idle, reader.bytesRead == bytes + 12 + stop.utf8.count else { return false }
        try Data(start.utf8).write(to: url, options: .atomic)
        guard reader.latest(url)?.state == .working else { return false }
        let rewrite = try FileHandle(forWritingTo: url)
        defer { try? rewrite.close() }
        try rewrite.truncate(atOffset: 0)
        guard reader.latest(url) == nil else { return false }
        try rewrite.write(contentsOf: Data((stop + String(repeating: " ", count: 100)).utf8))
        return reader.latest(url)?.state == .idle
    }
}

extension ActivityFixtures {
    static func displayChecks() -> Bool {
        for screen in [CGRect(x: -1920, y: 0, width: 1920, height: 1080),
                       CGRect(x: 0, y: -800, width: 1200, height: 800),
                       CGRect(x: 1512, y: 0, width: 1200, height: 1920)] {
            let anchor = CGPoint(x: screen.midX, y: screen.maxY - 20)
            let small = PanelBounds.frame(size: CGSize(width: 360, height: 400), topLeft: anchor, visible: screen)
            let large = PanelBounds.frame(size: CGSize(width: 360, height: 600), topLeft: anchor, visible: screen)
            guard small.maxY == large.maxY, small.minX == large.minX, screen.contains(large) else { return false }
            let moved = PanelBounds.frame(size: CGSize(width: 360, height: 600), topLeft: .zero, visible: screen)
            guard screen.contains(moved) else { return false }
        }
        return true
    }
}

extension ActivityFixtures {
    static func unindexedTurn() async throws -> [Session] {
        let root = try makeIndex(named: true, newChats: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date()
        let folder = SessionMonitor.logFolders(root: root, now: now)[0]
        let monitor = SessionMonitor(locations: SessionLocations(environment: ["CODEX_HOME": root.path]))
        _ = await monitor.codex(now: now)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for id in ["unindexed", "archived", "two"] {
            let log = """
            {"payload":{"id":"\(id)","cwd":"/tmp/Repo","source":"vscode"}}
            {"payload":{"type":"task_started","turn_id":"live"}}
            """
            try Data(log.utf8).write(to: folder.appendingPathComponent(id + ".jsonl"))
        }
        return await monitor.codex(now: now) ?? []
    }

    static func lockedHistory() async throws -> (String?, AgentState?, Bool) {
        let root = try makeIndex(named: true, newChats: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date()
        let folder = SessionMonitor.logFolders(root: root, now: now)[0]
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let log = """
        {"payload":{"id":"two","cwd":"/tmp/Repo","source":"vscode"}}
        {"payload":{"type":"task_started","turn_id":"live"}}
        """
        try Data(log.utf8).write(to: folder.appendingPathComponent("log.jsonl"))
        let monitor = SessionMonitor(locations: SessionLocations(environment: ["CODEX_HOME": root.path]))
        _ = await monitor.codex(now: now)
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open(root.appendingPathComponent("thread_history_10.sqlite").path, &db) == SQLITE_OK,
              sqlite3_exec(db, "BEGIN EXCLUSIVE", nil, nil, nil) == SQLITE_OK else { throw CocoaError(.fileReadUnknown) }
        let fallback = await monitor.codex(now: now, force: true)
        sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
        await monitor.invalidateCaches()
        let restored = await monitor.codex(now: now, force: true)
        return (fallback?.first?.displayName, fallback?.first?.state, restored?.count == 2)
    }
}
