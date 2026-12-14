import SwiftUI
import ServiceManagement

struct AgentPulseSettingsView: View {
    let runtime: AgentPulseRuntime
    @ObservedObject var activeAgentSettings: ActiveAgentSettings
    @ObservedObject var notificationPreferences: NotificationPreferences
    @State private var login = LaunchAtLoginService.live().health
    @State private var issue: String?
    @State private var tab = "General"

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 18) {
                if let image = AgentPulseImages.appIcon() {
                    Image(nsImage: image).resizable().frame(width: 48, height: 48)
                }
                Text("Agent Pulse").agentPulseFont(size: 20)
                ForEach(["General", "Appearance", "Notifications"], id: \.self) { name in
                    Button { tab = name } label: {
                        Label(name, systemImage: name == "General" ? "slider.horizontal.3" : name == "Appearance" ? "paintpalette" : "bell")
                            .frame(maxWidth: .infinity, alignment: .leading).padding(9)
                            .background(Color.primary.opacity(tab == name ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 9))
                    }.buttonStyle(.plain)
                }
                Spacer()
                Text("Version " + AgentPulseVersion.current).foregroundStyle(.secondary)
            }.padding(18).frame(width: 190).background(.regularMaterial)
            Divider()
            VStack(alignment: .leading, spacing: 22) {
                Text(tab).agentPulseFont(size: 24)
                switch tab {
                case "General":
                    Picker("Show in menu bar", selection: Binding(get: { activeAgentSettings.selection },
                        set: { runtime.setActiveAgentSelection($0) })) {
                        ForEach(ActiveAgentSelection.allCases) { Text($0.displayName).tag($0) }
                    }.pickerStyle(.segmented)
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
                    BrandColorSettings(appearance: runtime.appearance)
                    Divider()
                    Text("Activity").agentPulseFont(size: 15)
                    ForEach([AgentState.idle, .working, .waiting], id: \.rawValue) { state in
                        HStack {
                            Circle().fill(AgentPulseColors.pillStatusFill(for: state, brand: .primary)).frame(width: 12, height: 12)
                            Text(state.displayName)
                        }
                    }
                default:
                    ForEach(ActivityNotice.allCases, id: \.rawValue) { event in
                        Toggle(event.rawValue, isOn: Binding(get: { notificationPreferences.enabled(event) },
                            set: { notificationPreferences.set(event, enabled: $0) }))
                    }
                    Divider()
                    Toggle("Play sounds", isOn: Binding(get: { notificationPreferences.playsSounds },
                        set: { _ = notificationPreferences.setPlaysSounds($0) }))
                    Text("Alerts include project names. Click an alert to open the originating app when available.")
                        .foregroundStyle(.secondary)
                    Button("System notification settings") { NotificationSettings.open() }
                }
                Spacer()
            }.toggleStyle(.switch).padding(28).frame(maxWidth: .infinity, alignment: .leading)
        }
        .agentPulseFont(size: 14)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            login = LaunchAtLoginService.live().health
        }
    }
}
