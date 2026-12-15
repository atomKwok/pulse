import AppKit
import UserNotifications

@MainActor
final class AgentNotificationService: NSObject, UNUserNotificationCenterDelegate {
    private lazy var center = UNUserNotificationCenter.current()
    private let preferences: NotificationPreferences
    private var hosts: [String: String] = [:]

    init(preferences: NotificationPreferences) {
        self.preferences = preferences
        super.init()
        // Unbundled probe binaries have no notification center.
        #if !PANEL_PROBE
        center.delegate = self
        Task {
            do { _ = try await center.requestAuthorization(options: [.alert, .sound]) }
            catch { NSLog("Notification permission unavailable") }
        }
        #endif
    }

    private var pending: [String: Task<Void, Never>] = [:]
    private var recent = NoticeHistory()
    private var states: [AgentKind: [String: AgentState]] = [:]

    func keep(_ sessions: [Session], for agent: AgentKind) {
        states[agent] = sessions.reduce(into: [:]) { $0[$1.id] = $1.state }
        let prefix = agent.rawValue + "."
        let live = Set(sessions.map { prefix + $0.id })
        for key in Array(pending.keys) where key.hasPrefix(prefix) && !live.contains(key) {
            pending.removeValue(forKey: key)?.cancel()
        }
        for session in sessions where session.state == .idle && session.interrupted {
            pending.removeValue(forKey: prefix + session.id)?.cancel()
            hosts[prefix + session.id] = nil
        }
        hosts = hosts.filter { !$0.key.hasPrefix(prefix) || live.contains($0.key) }
        // Capture the origin even if the session was already running at launch.
        for session in sessions where session.cli && session.state != .idle {
            if let pid = session.pid, hosts[prefix + session.id] == nil {
                hosts[prefix + session.id] = Self.host(pid)
            }
        }
    }

    func send(_ session: Session, _ notice: ActivityNotice) {
        let key = session.agent.rawValue + "." + session.id
        guard recent.accept(key: key, turn: session.turn, event: notice) else { return }
        pending.removeValue(forKey: key)?.cancel()
        let origin = hosts[key]
        if notice == .finished { hosts[key] = nil }
        guard preferences.enabled(notice) else { return }
        pending[key] = Task { [weak self] in
            // Skip transient starts and brief idle gaps between tool calls.
            try? await Task.sleep(for: .milliseconds(notice == .attention ? 100 : 350))
            guard !Task.isCancelled, let self else { return }
            pending[key] = nil
            guard preferences.enabled(notice), NoticeHistory.relevant(notice, state: states[session.agent]?[session.id]) else { return }
            let content = UNMutableNotificationContent()
            content.title = NoticeHistory.title(session, notice)
            content.body = NoticeHistory.body(session, showProjects: preferences.showProjects)
            content.threadIdentifier = key
            content.userInfo = ["agent": session.agent.rawValue, "host": origin ?? ""]
            if preferences.playsSounds { content.sound = .default }
            do {
                try await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
            } catch { NSLog("Could not deliver session notification") }
        }
    }

    func permission() async -> String {
        #if PANEL_PROBE
        return "Allowed"
        #else
        switch await center.notificationSettings().authorizationStatus {
        case .authorized, .provisional: return "Allowed"
        case .denied: return "Blocked in System Settings"
        default: return "Not yet allowed"
        }
        #endif
    }

    func test(_ agent: AgentKind) async -> String {
        guard await permission() == "Allowed" else { return "Allow notifications in System Settings first." }
        let content = UNMutableNotificationContent()
        content.title = "Test notification"
        content.body = "Click to open " + agent.displayName
        content.userInfo = ["agent": agent.rawValue]
        if preferences.playsSounds { content.sound = .default }
        do {
            try await center.add(UNNotificationRequest(identifier: "test." + agent.rawValue, content: content, trigger: nil))
            return "Test submitted to Notification Center."
        } catch { return "Unable to send the test notification." }
    }

    private static func host(_ pid: Int32) -> String? {
        var current = pid
        for _ in 0..<24 {
            guard current > 1 else { break }
            if let app = NSRunningApplication(processIdentifier: current),
               app.activationPolicy == .regular, let id = app.bundleIdentifier { return id }
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout.size(ofValue: info))
            guard proc_pidinfo(current, PROC_PIDTBSDINFO, 0, &info, size) == size else { break }
            current = Int32(info.pbi_ppid)
        }
        return nil
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
        willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        let info = response.notification.request.content.userInfo
        let host = info["host"] as? String
        guard let raw = info["agent"] as? String, let agent = AgentKind(rawValue: raw) else { return }
        for id in await NoticeHistory.destinations(agent, host: host) {
            if await HostAppOpener.open(bundleID: id) { return }
        }
    }
}
