import AppKit

@MainActor
final class AgentPulseRuntime: NSObject, ObservableObject {
    let health = MonitorHealth()
    let updates = UpdateService()
    let store = AgentStatusStore()
    let usageStore: UsageStore
    let activeAgentSettings: ActiveAgentSettings
    let appearance = AppearanceSettings()
    let hotkeySettings = HotkeySettings()
    let notificationPreferences = NotificationPreferences()
    let appLauncher = AgentAppLauncher()
    private(set) lazy var notifications = AgentNotificationService(preferences: notificationPreferences)
    private var monitoring: Task<Void, Never>?

    #if PANEL_PROBE
    init(previewUsage: UsageStore) {
        activeAgentSettings = ActiveAgentSettings()
        usageStore = previewUsage
        super.init()
    }
    #endif

    override init() {
        let selection = ActiveAgentSettings()
        activeAgentSettings = selection
        usageStore = UsageStore(activeAgentsProvider: { selection.activeAgents })
        super.init()
        _ = notifications
        startMonitoring()
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(sleep), name: NSWorkspace.willSleepNotification, object: nil)
        center.addObserver(self, selector: #selector(wake), name: NSWorkspace.didWakeNotification, object: nil)
    }

    @objc private func sleep(_ notification: Notification) {
        monitoring?.cancel()
        usageStore.setSleeping(true)
    }

    @objc private func wake(_ notification: Notification) {
        store.restrict(to: [])
        startMonitoring()
        usageStore.setSleeping(false)
    }

    private func startMonitoring() {
        monitoring?.cancel()
        let agents = Set(activeAgentSettings.activeAgents)
        store.restrict(to: agents)
        for agent in AgentKind.allCases where !agents.contains(agent) { notifications.keep([], for: agent) }
        let monitor = SessionMonitor()
        monitoring = Task { [weak self] in
            let changes = SessionChanges()
            for await _ in changes.events {
                guard !Task.isCancelled else { return }
                if agents.contains(.claude) { self?.update(.claude, await monitor.claude()) }
                if agents.contains(.codex), let codex = await monitor.codex() { self?.update(.codex, codex) }
                let health = await monitor.health(for: agents)
                guard !Task.isCancelled else { return }
                self?.health.update(health)
                changes.watch(await monitor.watchedPaths(for: agents))
                try? await Task.sleep(for: .milliseconds(180))
            }
        }
    }

    isolated deinit {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        monitoring?.cancel()
    }

    private func update(_ agent: AgentKind, _ sessions: [Session]) {
        guard !Task.isCancelled else { return }
        notifications.keep(sessions, for: agent)
        store.update(agent, sessions: sessions) { session, notice in
            if activeAgentSettings.isActive(agent) { notifications.send(session, notice) }
        }
    }

    func setActiveAgentSelection(_ selection: ActiveAgentSelection) {
        guard activeAgentSettings.setSelection(selection) else { return }
        startMonitoring()
        Task { await usageStore.refresh(agents: selection.agents) }
    }
}
