import SwiftUI
import ServiceManagement

struct PulseSettingsView: View {
    let runtime: PulseRuntime
    @ObservedObject var activeAgentSettings: ActiveAgentSettings
    @ObservedObject var notificationPreferences: NotificationPreferences
    @State private var login = LaunchAtLoginService.live().health
    @State private var issue: String?
    @State private var tab = "General"
    @State private var permission = "Checking…"
    @State private var testResult: String?
    private let sections = ["General", "Appearance", "Notifications", "Privacy", "Diagnostics", "About"]
    private let icons = ["General": "slider.horizontal.3", "Appearance": "paintpalette",
                         "Notifications": "bell", "Privacy": "lock", "Diagnostics": "stethoscope", "About": "info.circle"]

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 18) {
                if let image = PulseImages.panelIcon {
                    Image(nsImage: image).resizable().frame(width: 48, height: 48)
                }
                Text("Pulse").pulseFont(size: 20)
                ForEach(sections, id: \.self) { name in
                    Button { tab = name } label: {
                        Label(name, systemImage: icons[name] ?? "gear")
                            .frame(maxWidth: .infinity, alignment: .leading).padding(9)
                            .background(Color.primary.opacity(tab == name ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 9))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                Spacer()
                Text("Version " + PulseVersion.current).foregroundStyle(.secondary)
            }.padding(18).frame(width: 190).background(.regularMaterial)
            Divider()
            VStack(alignment: .leading, spacing: 22) {
                Text(tab).pulseFont(size: 24)
                switch tab {
                case "General":
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Show in menu bar").pulseFont(size: 15)
                        ForEach(AgentKind.allCases) { agent in
                            Toggle(agent.displayName, isOn: Binding(
                                get: { activeAgentSettings.isActive(agent) },
                                set: { runtime.setAgentEnabled($0, for: agent) }
                            ))
                            .disabled(!activeAgentSettings.canDisable(agent))
                        }
                    }
                    Divider()
                    Toggle("Launch at login", isOn: Binding(get: { LaunchAtLoginPresentation.isOn(login) }, set: { enabled in
                        do { login = try LaunchAtLoginService.live().setEnabled(enabled); issue = nil }
                        catch { issue = error.localizedDescription; login = LaunchAtLoginService.live().health }
                    })).disabled(!LaunchAtLoginPresentation.canChange(login))
                    Text(issue ?? LaunchAtLoginPresentation.guidance(login)).foregroundStyle(.secondary)
                    if login == .requiresApproval {
                        Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }
                    }
                    Divider()
                    HStack { Text("Toggle pinned panel"); Spacer(); HotkeyRecorder(settings: runtime.hotkeySettings) }
                    Text("Usage refreshes every 5 minutes in the background and every minute while the panel is open. Use the refresh button to check now.")
                        .foregroundStyle(.secondary)
                case "Appearance":
                    PillPreview(appearance: runtime.appearance, agents: activeAgentSettings.activeAgents)
                    BrandColorSettings(appearance: runtime.appearance)
                    Divider()
                    Text("Activity").pulseFont(size: 15)
                    ForEach([AgentState.idle, .working, .waiting, .unknown], id: \.rawValue) { state in
                        HStack {
                            Circle().fill(PulseColors.pillStatusFill(for: state, brand: .primary)).frame(width: 12, height: 12)
                            Text(state.displayName)
                        }
                    }
                case "Diagnostics":
                    ScrollView {
                        DiagnosticsView(health: runtime.health, usage: runtime.usageStore,
                                        agents: activeAgentSettings.activeAgents, permission: permission,
                                        refreshAll: runtime.refreshAll)
                    }
                case "About":
                    Text("Pulse " + PulseVersion.current).pulseFont(size: 18)
                    Text("Menu bar session activity and account usage for macOS.")
                    UpdateSettings(service: runtime.updates)
                    if let url = Bundle.main.url(forResource: "ThirdPartyNotices", withExtension: "txt") {
                        Button("Third-party notices") { NSWorkspace.shared.open(url) }
                    }
                    if let url = Bundle.main.url(forResource: "OFL", withExtension: "txt") {
                        Button("Bricolage Grotesque license") { NSWorkspace.shared.open(url) }
                    }
                case "Privacy":
                    Toggle("Show project names in notifications", isOn: $notificationPreferences.showProjects)
                    Text("This applies to future alerts. Delivered notifications stay in Notification Center.")
                        .foregroundStyle(.secondary)
                    Divider()
                    Text("Local activity").pulseFont(size: 15)
                    Text("Enabled agents use local session files and databases. Recent log entries can contain conversation text. Pulse keeps activity and usage in memory and does not save transcripts.")
                    Text("Account usage").pulseFont(size: 15)
                    Text("Token totals come from local project and session logs for the selected days. Plan checks use the clients’ own sign-ins and recent local readings. Pulse does not read Keychain or manage account credentials.")
                default:
                    ForEach(ActivityNotice.allCases, id: \.rawValue) { event in
                        Toggle(event.rawValue, isOn: Binding(get: { notificationPreferences.enabled(event) },
                            set: { notificationPreferences.set(event, enabled: $0) }))
                    }
                    Divider()
                    Toggle("Play sounds", isOn: Binding(get: { notificationPreferences.playsSounds },
                        set: { _ = notificationPreferences.setPlaysSounds($0) }))
                    Text("Click an alert to open the originating app when available. Claude reports idle after both completion and interruption.")
                        .foregroundStyle(.secondary)
                    HStack {
                        Text(permission)
                        Spacer()
                        Button("System Settings") { NotificationSettings.open() }
                    }
                    HStack {
                        ForEach(activeAgentSettings.activeAgents) { agent in
                            Button("Test " + agent.displayName) {
                                Task { testResult = await runtime.notifications.test(agent) }
                            }
                        }
                    }
                    if let testResult { Text(testResult).foregroundStyle(.secondary) }
                }
                Spacer()
            }.toggleStyle(.switch).padding(28).frame(maxWidth: .infinity, alignment: .leading)
        }
        .pulseFont(size: 14)
        .task(id: tab) { permission = await runtime.notifications.permission() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            login = LaunchAtLoginService.live().health
            Task { permission = await runtime.notifications.permission() }
        }
    }
}
