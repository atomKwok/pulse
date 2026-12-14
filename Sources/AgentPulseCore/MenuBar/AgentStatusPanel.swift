import AppKit
import SwiftUI

struct AgentStatusPanel: View {
    @ObservedObject var store: AgentStatusStore
    @ObservedObject var usageStore: UsageStore
    @ObservedObject var appearance: AppearanceSettings
    @ObservedObject var activeAgentSettings: ActiveAgentSettings
    @ObservedObject var appLauncher: AgentAppLauncher
    var openSettings: () -> Void
    var resize: () -> Void
    var dismiss: () -> Void

    // Keep disclosures stable when ViewThatFits switches to its scrolling layout.
    @State private var sessionsOpen: [AgentKind: Bool] = [:]
    @State private var limitsOpen: [AgentKind: Bool] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header

            Divider()

            ViewThatFits(in: .vertical) {
                rows.fixedSize(horizontal: false, vertical: true)
                ScrollView { rows }
            }

            Divider()

            HStack {
                Button {
                    openSettings()
                } label: {
                    Label("Settings", systemImage: "gearshape")
                }
                Spacer()
                Button {
                    NSApplication.shared.terminate(nil)
                } label: {
                    Label("Quit", systemImage: "power")
                }
                .keyboardShortcut("q")
            }.buttonStyle(.plain)
        }
        .padding(16)
        .frame(width: 360)
        .onChange(of: sessionsOpen) { _, _ in resize() }
        .onChange(of: limitsOpen) { _, _ in resize() }
        .agentPulseFont(size: 13)
    }

    private func disclosure(_ values: Binding<[AgentKind: Bool]>, for agent: AgentKind) -> Binding<Bool> {
        Binding(get: { values.wrappedValue[agent] ?? false }, set: { values.wrappedValue[agent] = $0 })
    }

    private var rows: some View {
        VStack(spacing: 12) {
            ForEach(Array(activeSnapshots.enumerated()), id: \.element.id) { index, snapshot in
                if index > 0 {
                    Divider()
                }
                AgentStatusRow(
                    snapshot: snapshot,
                    usage: usageStore.snapshot(for: snapshot.agent),
                    availability: usageStore.status(for: snapshot.agent).availability,
                    accent: appearance.color(for: snapshot.agent),
                    isAppUnavailable: appLauncher.unavailableAgents.contains(snapshot.agent),
                    openApp: {
                        openAgentApp(snapshot.agent)
                    },
                    expanded: disclosure($sessionsOpen, for: snapshot.agent),
                    limits: disclosure($limitsOpen, for: snapshot.agent)
                )
            }
        }
    }

    private var activeSnapshots: [AgentStatusSnapshot] {
        activeAgentSettings.activeAgents.compactMap { store.snapshots[$0] }
    }

    private func openAgentApp(_ agent: AgentKind) {
        Task {
            if await appLauncher.open(agent) {
                dismiss()
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            AgentPulseHeaderLogo()

            VStack(alignment: .leading, spacing: 2) {
                Text("Agent Pulse")
                    .agentPulseFont(size: 16)
                Text(UsageWindowFormatter.lastUpdatedText(usageStore.lastUpdated, now: Date()))
                    .agentPulseFont(size: 11)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Button {
                Task { await usageStore.refresh(trigger: .manual) }
            } label: {
                // Fixed footprint so swapping between the icon and the spinner
                // can't nudge the header (and thus the dropdown) size.
                ZStack {
                    if usageStore.isRefreshing {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .disabled(usageStore.isRefreshing)
            .help("Refresh usage")
        }
    }
}

private struct AgentPulseHeaderLogo: View {
    var body: some View {
        if let image = AgentPulseImages.appIcon(size: NSSize(width: 32, height: 32)) {
            Image(nsImage: image)
                .resizable()
                .frame(width: 32, height: 32)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        } else {
            Image(systemName: "waveform.path.ecg")
                .font(.title2)
                .symbolRenderingMode(.hierarchical)
                .frame(width: 32, height: 32)
        }
    }
}
