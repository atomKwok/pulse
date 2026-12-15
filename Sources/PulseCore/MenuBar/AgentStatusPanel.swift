import AppKit
import SwiftUI

struct AgentStatusPanel: View {
    static let width: CGFloat = 460
    @ObservedObject var store: AgentStatusStore
    @ObservedObject var usageStore: UsageStore
    @ObservedObject var appearance: AppearanceSettings
    @ObservedObject var activeAgentSettings: ActiveAgentSettings
    @ObservedObject var appLauncher: AgentAppLauncher
    var openSettings: () -> Void
    var resize: () -> Void
    var dismiss: () -> Void
    var refreshAll: () -> Void

    // Keep disclosures stable when ViewThatFits switches to its scrolling layout.
    @State private var sessionsOpen: [AgentKind: Bool] = [:]
    @State private var usageOpen = false
    @State private var limitsOpen: [AgentKind: Bool] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header

            SectionDivider()

            ViewThatFits(in: .vertical) {
                rows.fixedSize(horizontal: false, vertical: true)
                ScrollView { rows }.scrollIndicators(.hidden)
            }

            SectionDivider()

            HStack {
                Button {
                    openSettings()
                } label: {
                    Label("Settings", systemImage: "gearshape")
                        .frame(minWidth: 104, minHeight: 26, alignment: .leading)
                        .contentShape(Rectangle())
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
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .frame(width: Self.width)
        .onChange(of: sessionsOpen) { _, _ in resize() }
        .onChange(of: usageOpen) { _, _ in resize() }
        .onChange(of: limitsOpen) { _, _ in resize() }
        .pulseFont(size: 13)
    }

    private func disclosure(_ values: Binding<[AgentKind: Bool]>, for agent: AgentKind) -> Binding<Bool> {
        Binding(get: { values.wrappedValue[agent] ?? false }, set: { values.wrappedValue[agent] = $0 })
    }

    private var rows: some View {
        VStack(spacing: 18) {
            ForEach(Array(activeSnapshots.enumerated()), id: \.element.id) { index, snapshot in
                if index > 0 {
                    SectionDivider()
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
            SectionDivider()
            TokenSection(agents: activeAgentSettings.activeAgents,
                         snapshots: usageStore.snapshots, appearance: appearance, expanded: $usageOpen, resize: resize)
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
        HStack(spacing: 7) {
            PulseHeaderLogo()

            VStack(alignment: .leading, spacing: 2) {
                Text("Pulse")
                    .pulseFont(size: 16)
                Text(usageStore.refreshLabel)
                    .pulseFont(size: 11)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Button {
                refreshAll()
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
            .disabled(usageStore.manualPending)
            .help(usageStore.manualPending ? "Refresh queued" : "Refresh activity and usage")
        }
    }
}

private struct PulseHeaderLogo: View {
    var body: some View {
        if let image = PulseImages.panelIcon {
            Image(nsImage: image)
                .resizable()
                // The 824-unit tile sits inside a 1024-unit app icon canvas.
                .frame(width: 32 * 1024 / 824.0, height: 32 * 1024 / 824.0)
                .frame(width: 32, height: 32)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        } else {
            Image(systemName: "waveform.path.ecg")
                .font(.title2)
                .symbolRenderingMode(.hierarchical)
                .frame(width: 32, height: 32)
        }
    }
}

/// Section separator for the dropdown: heavier and brighter than the system
/// hairline so the agent, usage and footer groups read as distinct blocks.
struct SectionDivider: View {
    var body: some View {
        Rectangle()
            .fill(.primary.opacity(0.16))
            .frame(height: 1.5)
            .frame(maxWidth: .infinity)
            .accessibilityHidden(true)
    }
}
