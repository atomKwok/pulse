import AppKit
import UserNotifications

@MainActor
final class AgentNotificationService: NSObject, UNUserNotificationCenterDelegate {
    private let center = UNUserNotificationCenter.current()
    private let preferences: NotificationPreferences
    private var hosts: [String: String] = [:]

    init(preferences: NotificationPreferences) {
        self.preferences = preferences
        super.init()
        center.delegate = self
        Task {
            do { _ = try await center.requestAuthorization(options: [.alert, .sound]) }
            catch { NSLog("Notification permission unavailable: %@", error.localizedDescription) }
        }
    }

    func send(_ session: Session, _ notice: ActivityNotice) {
        let key = session.agent.rawValue + "." + session.id
        if let pid = session.pid, session.cli, let host = Self.host(pid) { hosts[key] = host }
        let cached = hosts[key]
        if notice == .finished { hosts[key] = nil }
        guard preferences.enabled(notice) else { return }
        Task {
            var host = cached
            if session.cli, session.agent == .codex, host == nil, UUID(uuidString: session.id) != nil {
                let lock = FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent(".codex/thread-writer-locks/\(session.id).lock")
                if let output = try? await ProcessRunner.run(executable: "lsof", arguments: ["-Fp", lock.path], timeout: 2),
                   let line = output.split(separator: "\n").first(where: { $0.first == "p" }),
                   let pid = Int32(line.dropFirst()) {
                    host = Self.host(pid)
                    if notice != .finished { hosts[key] = host }
                }
            }
            let content = UNMutableNotificationContent()
            content.title = session.agent.displayName + " " + notice.rawValue.lowercased()
            content.body = [session.project, session.source].filter { !$0.isEmpty }.joined(separator: " · ")
            content.threadIdentifier = key
            content.userInfo = ["agent": session.agent.rawValue, "host": host ?? ""]
            if preferences.playsSounds { content.sound = .default }
            do {
                try await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
            } catch { NSLog("Notification failed: %@", error.localizedDescription) }
        }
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
        if let host = info["host"] as? String, !host.isEmpty, await HostAppOpener.open(bundleID: host) { return }
        guard let raw = info["agent"] as? String, let agent = AgentKind(rawValue: raw) else { return }
        for id in await AgentAppLauncher.bundleIDCandidates(for: agent) {
            if await HostAppOpener.open(bundleID: id) { return }
        }
    }
}
