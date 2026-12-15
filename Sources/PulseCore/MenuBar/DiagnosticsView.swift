import SwiftUI

struct DiagnosticsView: View {
    @ObservedObject var health: MonitorHealth
    @ObservedObject var usage: UsageStore
    let agents: [AgentKind]
    let permission: String
    let refreshAll: () -> Void
    @State private var copied = false

    private func section(_ agent: AgentKind) -> String {
        SafeDiagnostics.summary(usage.snapshot(for: agent), activity: health.sources[agent], success: usage.lastSuccess[agent],
                                historySuccess: usage.lastHistorySuccess[agent])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(agents) { agent in
                Text(section(agent)).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
            }
            Text("Notifications — " + permission)
            HStack {
                Button(copied ? "Copied" : "Copy diagnostics") {
                    let report = ["Pulse " + PulseVersion.current] + agents.map(section) + ["Notifications — " + permission]
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(report.joined(separator: "\n\n"), forType: .string)
                }
                Button(usage.manualPending ? "Refresh queued" : "Refresh activity and usage") {
                    copied = false
                    refreshAll()
                }.disabled(usage.manualPending)
            }
            Text("The report includes the version and status shown here. It omits project names, paths and account details.")
                .foregroundStyle(.secondary)
        }
    }
}

struct PillPreview: View {
    @ObservedObject var appearance: AppearanceSettings
    let agents: [AgentKind]

    var body: some View {
        MenuBarPillsContent(pills: agents.map {
            MenuBarPill(agent: $0, label: $0.pillLabel, usageText: "24/68", state: .idle)
        }, brandColor: { appearance.color(for: $0) }, labelSectionWidth: 32, usageSectionWidth: 58)
        .accessibilityLabel("Menu bar color preview")
    }
}
