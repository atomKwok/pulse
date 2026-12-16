import SwiftUI

struct AgentStatusRow: View {
    let snapshot: AgentStatusSnapshot
    let usage: AgentUsageSnapshot
    let availability: UsageAvailability
    let accent: Color
    let isAppUnavailable: Bool
    let openApp: () -> Void
    @Binding var expanded: Bool
    @Binding var limits: Bool

    private var indicator: Color {
        switch snapshot.state {
        case .working: return .mint
        case .waiting: return .orange
        case .idle, .unknown: return .secondary
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 9) {
                Button(action: openApp) {
                    HStack(spacing: 7) {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(accent)
                            .frame(width: 32, height: 32)
                            .overlay {
                                if let symbol = PulseImages.symbol(for: snapshot.agent) {
                                    Image(nsImage: symbol).resizable().scaledToFit().padding(5)
                                } else {
                                    Text(snapshot.agent.pillLabel).pulseFont(size: 15).foregroundStyle(.white)
                                }
                            }
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(snapshot.agent.displayName).pulseFont(size: 15)
                            if let plan = usage.detail, !plan.isEmpty {
                                Text(plan).lineLimit(1).help(plan).foregroundStyle(.secondary).pulseFont(size: 11)
                            }
                        }
                    }
                }
                .buttonStyle(.plain)
                .help("Open " + snapshot.agent.displayName)
                Spacer()
                Circle().fill(indicator).frame(width: 7, height: 7)
                Text(snapshot.state.displayName).pulseFont(size: 12)
            }
            if isAppUnavailable { Text("App not found").foregroundStyle(.secondary) }
            if usage.windows.isEmpty {
                if snapshot.agent == .claude && availability == .notLoggedIn {
                    Text("Sign in to Claude Code to see plan limits.")
                        .foregroundStyle(.secondary)
                        .help("Run claude auth login in Terminal, then refresh usage.")
                } else if snapshot.agent == .gemini && availability == .notLoggedIn {
                    Text("Sign in to Gemini to see plan limits.")
                        .foregroundStyle(.secondary)
                        .help("Run agy login in Terminal, then refresh usage.")
                } else {
                    Text(UsageWindowFormatter.availabilityMessage(availability) ?? "Checking usage…")
                        .foregroundStyle(.secondary).lineLimit(2)
                }
            }
            ForEach([usage.fiveHour, usage.weekly].filter { $0.usedPercentage != nil }) { window in
                UsageBar(label: window.id, window: window, accent: accent)
            }
            HStack {
                disclosure("\(snapshot.sessions.count) " + (snapshot.sessions.count == 1 ? "session" : "sessions"), $expanded)
                    .disabled(snapshot.sessions.isEmpty)
                Spacer()
                if !usage.additional.isEmpty { disclosure("Other limits", $limits) }
            }
            if limits {
                ForEach(usage.additional) { window in
                    UsageBar(label: window.id, window: window, accent: accent)
                }
            }
            if expanded && !snapshot.sessions.isEmpty {
                SessionList(sessions: snapshot.sessions).equatable()
            }
        }.pulseFont(size: 12)
    }

    private func disclosure(_ title: String, _ binding: Binding<Bool>) -> some View {
        Button {
            binding.wrappedValue.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: binding.wrappedValue ? "chevron.down" : "chevron.right")
                    .imageScale(.small).frame(width: 10)
                Text(title)
            }
        }.buttonStyle(.plain).foregroundStyle(.secondary)
    }
}


private struct SessionList: View, Equatable {
    let sessions: [Session]

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(sessions) { item in
                    HStack(spacing: 5) {
                        Text(item.project.isEmpty ? "Untitled" : item.project)
                            .lineLimit(1).truncationMode(.middle).frame(maxWidth: 90, alignment: .leading)
                            .fixedSize(horizontal: true, vertical: false)
                        Text("· " + item.source).foregroundStyle(.secondary).fixedSize()
                        if let name = item.displayName {
                            Text("·").foregroundStyle(.secondary)
                            Text(name).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        Text(item.state.displayName).foregroundStyle(.secondary).fixedSize()
                    }
                    .frame(height: 25)
                    .help(item.rowLabel)
                }
            }
        }.frame(height: CGFloat(min(sessions.count, 4)) * 25)
    }
}
