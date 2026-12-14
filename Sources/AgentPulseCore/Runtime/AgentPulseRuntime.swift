import Foundation
import AgentPulseBridgeSupport

@MainActor
final class AgentPulseRuntime: ObservableObject {
    let store: AgentStatusStore
    let usageStore: UsageStore
    let settings: AgentPulseSettings
    let activeAgentSettings: ActiveAgentSettings
    let appearance: AppearanceSettings
    let hotkeySettings: HotkeySettings
    let notificationPreferences: NotificationPreferences
    let appLauncher = AgentAppLauncher()

    @Published private(set) var serverStatus = "Starting local server..."

    private let notificationService: AgentNotificationService
    private var server: LocalEventServer?
    private var timer: Timer?
    private var latestSelfTestReceipt: BridgeSelfTestReceipt?

    var endpoint: String {
        "http://127.0.0.1:\(settings.port)"
    }

    var maskedToken: String {
        guard settings.token.count > 12 else {
            return settings.token
        }

        return "\(settings.token.prefix(6))...\(settings.token.suffix(6))"
    }

    convenience init() {
        let activeAgentSettings = ActiveAgentSettings()
        self.init(
            store: AgentStatusStore(),
            usageStore: UsageStore(
                activeAgentsProvider: {
                    activeAgentSettings.activeAgents
                }
            ),
            settings: AgentPulseSettings(),
            activeAgentSettings: activeAgentSettings,
            appearance: AppearanceSettings(),
            hotkeySettings: HotkeySettings(),
            notificationPreferences: NotificationPreferences()
        )
    }

    init(
        store: AgentStatusStore,
        usageStore: UsageStore,
        settings: AgentPulseSettings,
        activeAgentSettings: ActiveAgentSettings,
        appearance: AppearanceSettings,
        hotkeySettings: HotkeySettings,
        notificationPreferences: NotificationPreferences
    ) {
        self.store = store
        self.usageStore = usageStore
        self.settings = settings
        self.activeAgentSettings = activeAgentSettings
        self.appearance = appearance
        self.hotkeySettings = hotkeySettings
        self.notificationPreferences = notificationPreferences
        self.notificationService = AgentNotificationService(
            notificationPreferences: notificationPreferences
        )

        startServer()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak store] _ in
            Task { @MainActor in
                store?.tick()
            }
        }
    }

    func refreshUsage() {
        Task { await usageStore.refresh(trigger: .manual) }
    }

    func setNotificationSoundsEnabled(_ enabled: Bool) {
        guard notificationPreferences.setPlaysSounds(enabled), enabled else {
            return
        }
        notificationService.requestSoundAuthorization()
    }

    func setActiveAgentSelection(_ selection: ActiveAgentSelection) {
        let previouslyActive = Set(activeAgentSettings.activeAgents)
        guard activeAgentSettings.setSelection(selection) else {
            return
        }

        let newlyActive = activeAgentSettings.activeAgents.filter {
            !previouslyActive.contains($0)
        }
        Task {
            if !newlyActive.isEmpty {
                await usageStore.refresh(agents: newlyActive)
            }
        }
    }

    deinit {
        server?.stop()
        timer?.invalidate()
    }

    func clearCompleted() {
        store.clearCompleted()
    }

    func sendTestEvent(agent: AgentKind) {
        sendTestEvent(agent: agent, state: .working, event: "ManualStart")
    }

    func stopTestEvent(agent: AgentKind) {
        sendTestEvent(agent: agent, state: .done, event: "ManualStop")
    }

    private func sendTestEvent(agent: AgentKind, state: AgentState, event: String) {
        ingest(
            AgentEvent(
                agent: agent,
                state: state,
                event: event,
                sessionID: nil,
                cwd: FileManager.default.currentDirectoryPath,
                project: "agent-pulse",
                timestamp: Date(),
                source: "manual-test"
            )
        )
    }

    func copyEndpoint() {
        Pasteboard.copy(endpoint)
    }

    func copyToken() {
        Pasteboard.copy(settings.token)
    }

    func copyStateJSON() {
        let response = ServerStateResponse(store: store, selfTest: latestSelfTestReceipt)
        if let data = try? AgentPulseJSON.encoder.encode(response),
           let value = String(data: data, encoding: .utf8) {
            Pasteboard.copy(value)
        }
    }

    func regenerateToken() {
        settings.regenerateToken()
        if let server {
            server.updateToken(settings.token)
        } else {
            serverStatus = "Starting local server..."
            startServer()
        }
    }

    private func startServer() {
        let statusHandler: (String) -> Void = { [weak self] status in
            Task { @MainActor in
                self?.serverStatus = status
            }
        }

        let server = LocalEventServer(
            port: settings.port,
            token: settings.token,
            eventHandler: { [weak self] event in
                await MainActor.run {
                    self?.ingest(event)
                }
            },
            stateProvider: { [weak self] in
                await MainActor.run {
                    ServerStateResponse(
                        store: self?.store,
                        selfTest: self?.latestSelfTestReceipt
                    )
                }
            },
            clearHandler: { [weak store] in
                await MainActor.run {
                    store?.clearCompleted()
                }
            },
            statusHandler: statusHandler
        )

        do {
            try server.start()
            self.server = server
        } catch {
            serverStatus = "Server failed: \(error.localizedDescription)"
        }
    }

    private func ingest(_ event: AgentEvent) {
        if let receipt = BridgeSelfTestEventReceipt.make(from: event) {
            latestSelfTestReceipt = receipt
            return
        }

        let previousSnapshot = store.snapshots[event.agent] ?? .idle(agent: event.agent)
        let previousState = store.effectiveState(for: previousSnapshot)

        store.ingest(event)

        guard activeAgentSettings.isActive(event.agent) else {
            return
        }

        guard let newSnapshot = store.snapshots[event.agent] else {
            return
        }

        notificationService.handleTransition(
            agent: event.agent,
            previousState: previousState,
            newSnapshot: newSnapshot,
            newState: store.effectiveState(for: newSnapshot)
        )
    }
}

enum BridgeSelfTestEventReceipt {
    static func make(from event: AgentEvent) -> BridgeSelfTestReceipt? {
        guard let identifier = BridgeSelfTestProtocol.identifier(from: event.sessionID) else {
            return nil
        }

        return BridgeSelfTestReceipt(
            identifier: identifier,
            integration: event.agent.rawValue,
            source: event.source ?? "",
            event: event.event,
            timestamp: event.timestamp.map(formatTimestamp) ?? ""
        )
    }

    private static func formatTimestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }
}
