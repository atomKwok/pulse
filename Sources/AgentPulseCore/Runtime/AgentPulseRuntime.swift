import Foundation

@MainActor
final class AgentPulseRuntime: ObservableObject {
    let store = AgentStatusStore()
    let usageStore: UsageStore
    let activeAgentSettings: ActiveAgentSettings
    let appearance = AppearanceSettings()
    let hotkeySettings = HotkeySettings()
    let notificationPreferences = NotificationPreferences()
    let appLauncher = AgentAppLauncher()
    private let notifications: AgentNotificationService
    private var monitoring: Task<Void, Never>?

    init() {
        let selection = ActiveAgentSettings()
        activeAgentSettings = selection
        usageStore = UsageStore(activeAgentsProvider: { selection.activeAgents })
        notifications = AgentNotificationService(preferences: notificationPreferences)
        startMonitoring()
    }

    private func startMonitoring() {
        monitoring?.cancel()
        let agents = Set(activeAgentSettings.activeAgents)
        store.restrict(to: agents)
        let monitor = SessionMonitor()
        monitoring = Task { [weak self] in
            let changes = SessionChanges()
            for await _ in changes.events {
                guard !Task.isCancelled else { return }
                if agents.contains(.claude) { self?.update(.claude, await monitor.claude()) }
                if agents.contains(.codex), let codex = await monitor.codex() { self?.update(.codex, codex) }
                changes.watch(await monitor.watchedPaths(for: agents))
                try? await Task.sleep(for: .milliseconds(180))
            }
        }
    }

    deinit { monitoring?.cancel() }

    private func update(_ agent: AgentKind, _ sessions: [Session]) {
        guard !Task.isCancelled else { return }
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
