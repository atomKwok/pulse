import AppKit

@MainActor
final class PulseRuntime: NSObject, ObservableObject {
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
    private weak var sessionChanges: SessionChanges?
    private var forceScan = false
    private var rediscover = false
    private var monitoring: Task<Void, Never>?

    #if PANEL_PROBE
    init(previewUsage: UsageStore) {
        activeAgentSettings = ActiveAgentSettings()
        usageStore = previewUsage
        super.init()
    }
    #endif

    override init() {
        if UserDefaults.standard.string(forKey: "usage.period") == "13W" {
            UserDefaults.standard.set(TokenPeriod.quarter.rawValue, forKey: "usage.period")
        }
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

    func panelDidOpen() {
        usageStore.setVisible(true)
        forceScan = true
        sessionChanges?.requestScan()
    }

    func refreshAll() {
        rediscover = true
        forceScan = true
        sessionChanges?.requestScan()
        Task { await usageStore.refresh(trigger: .manual) }
    }

    private func startMonitoring() {
        monitoring?.cancel()
        let agents = Set(activeAgentSettings.activeAgents)
        store.restrict(to: agents)
        for agent in AgentKind.allCases where !agents.contains(agent) { notifications.keep([], for: agent) }
        let monitor = SessionMonitor()
        monitoring = Task { [weak self] in
            let changes = SessionChanges()
            self?.sessionChanges = changes
            for await _ in changes.events {
                guard !Task.isCancelled else { return }
                let force = self?.forceScan == true
                self?.forceScan = false
                if self?.rediscover == true {
                    self?.rediscover = false
                    await monitor.invalidateCaches()
                }
                var readings: [AgentKind: [Session]] = [:]
                if agents.contains(.claude) { readings[.claude] = await monitor.claude() }
                if agents.contains(.codex) { readings[.codex] = await monitor.codex(force: force) }
                if agents.contains(.gemini) { readings[.gemini] = await monitor.gemini() }
                let health = await monitor.health(for: agents)
                guard !Task.isCancelled else { return }
                self?.health.update(health)
                for (agent, sessions) in readings {
                    self?.update(agent, sessions, available: health[agent] != .unavailable)
                }
                changes.watch(await monitor.watchedPaths(for: agents))
                try? await Task.sleep(for: .milliseconds(180))
            }
        }
    }

    isolated deinit {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        monitoring?.cancel()
    }

    private func update(_ agent: AgentKind, _ sessions: [Session], available: Bool) {
        guard !Task.isCancelled else { return }
        notifications.keep(sessions, for: agent)
        store.update(agent, sessions: sessions, available: available) { session, notice in
            if activeAgentSettings.isActive(agent) { notifications.send(session, notice) }
        }
    }

    func setActiveAgentSelection(_ selection: ActiveAgentSelection) {
        guard activeAgentSettings.setSelection(selection) else { return }
        startMonitoring()
        Task { await usageStore.refresh(agents: selection.agents) }
    }

    func setAgentEnabled(_ enabled: Bool, for agent: AgentKind) {
        guard activeAgentSettings.setEnabled(enabled, for: agent) else { return }
        startMonitoring()
        if enabled {
            Task { await usageStore.refresh(agents: [agent]) }
        }
    }
}
