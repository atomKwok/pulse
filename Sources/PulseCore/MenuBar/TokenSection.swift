import SwiftUI

extension LocalTokenUsage {
    var apiValueLabel: String {
        guard apiValue != nil else { return "API value unavailable" }
        return "API ≈ " + dollarAmount + (pricedTokens < total ? " (priced tokens only)" : "")
    }

    var dollarAmount: String {
        guard let apiValue else { return "—" }
        let amount = apiValue > 0 && apiValue < 0.01
            ? "<$0.01"
            : apiValue.formatted(.currency(code: "USD").locale(Locale(identifier: "en_US")))
        return amount
    }

    var apiValueHelp: String {
        guard apiValue != nil else { return "No matching model prices for this period." }
        let missing = total - pricedTokens
        let detail = missing > 0 ? " Excludes \(missing.formatted()) tokens without known rates." : ""
        return "Estimated API value at standard USD token prices. Your subscription bill may differ." + detail
    }
}

struct TokenSection: View {
    let agents: [AgentKind]
    let snapshots: [AgentKind: AgentUsageSnapshot]
    @ObservedObject var appearance: AppearanceSettings
    @Binding var expanded: Bool
    var resize: () -> Void
    @AppStorage("usage.period") private var period: TokenPeriod = .month
    @AppStorage("usage.agents") private var selection: ActiveAgentSelection = .all
    @AppStorage("usage.metric") private var metric: UsageMetric = .value

    private var availableOptions: [ActiveAgentSelection] {
        [.all] + agents.map { agent in
            switch agent {
            case .claude: .claude
            case .codex: .codex
            case .gemini: .gemini
            }
        }
    }

    private var effectiveSelection: ActiveAgentSelection {
        availableOptions.contains(selection) ? selection : .all
    }

    private var selected: [AgentKind] {
        agents.count == 1 ? agents : effectiveSelection.agents.filter(agents.contains)
    }

    private func readingHistory(_ agent: AgentKind) -> Bool {
        guard let snapshot = snapshots[agent] else { return true }
        return snapshot.scanningHistory || UsageAvailabilityClassifier.status(for: snapshot).availability == .loading
    }

    var body: some View {
        let histories = selected.reduce(into: [AgentKind: TokenHistory]()) { result, agent in
            result[agent] = snapshots[agent]?.tokenHistory
        }
        let report = TokenReport(histories: histories, period: period, metric: metric)
        let palette = ChartColors(appearance: appearance)
        VStack(spacing: 10) {
            HStack {
                Text("Usage").pulseFont(size: 17)
                Spacer()
                if agents.count > 1 {
                    HStack(spacing: 1) {
                        ForEach(availableOptions) { option in
                            filter(option.displayName(activeCount: agents.count), selected: option == effectiveSelection,
                                   dot: option == .all ? nil : appearance.color(for: option.agents[0])) {
                                selection = option
                            }
                        }
                    }.padding(2).background(.primary.opacity(0.06), in: Capsule())
                } else if let agent = agents.first {
                    Text(agent.displayName).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 2) {
                ForEach(TokenPeriod.allCases, id: \.self) { option in
                    filter(option.rawValue, selected: option == period, flexible: true) { period = option }
                }
            }.padding(2).background(.primary.opacity(0.055), in: Capsule())

            if histories.isEmpty {
                Text(selected.contains(where: readingHistory)
                     ? "Reading local usage…" : "No local token records")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 62)
                    .chartSurface()
            } else {
                if histories.values.contains(where: { $0.incomplete }) {
                    Text("Partial history · Some session archives could not be read")
                        .pulseFont(size: 11).foregroundStyle(.secondary)
                }
                if histories.count < selected.count, let missing = selected.first(where: { histories[$0] == nil }) {
                    Text(readingHistory(missing) ? "Reading " + missing.displayName + " history…" : "Showing available data · No readings yet for " + missing.displayName)
                        .pulseFont(size: 11).foregroundStyle(.secondary)
                }
                let total = report.total.total
                HStack(spacing: 10) {
                    metricButton(.value, amount: total.apiValue == nil ? "Unavailable" : "≈ " + total.dollarAmount,
                                 pricedOnly: total.apiValue != nil && total.pricedTokens < total.total)
                        .help(total.apiValueHelp)
                    metricButton(.tokens, amount: total.total.formatted(.number.notation(.compactName).precision(.significantDigits(1...4))))
                        .help("\(total.total.formatted()) total · \((total.total - total.output).formatted()) input · \(total.output.formatted()) output")
                }
                if expanded {
                    UsageTrend(report: report, palette: palette)
                    HStack(spacing: 10) {
                        UsageRanking(title: "Models", symbol: "cpu", report: report, groups: report.models, palette: palette)
                        UsageRanking(title: "Projects", symbol: "folder", report: report, groups: report.projects, palette: palette)
                    }
                    UsageActivity(report: report)
                }
                detailsToggle
            }
        }
        .lineLimit(1)
        .pulseFont(size: 12)
        .onChange(of: selection) { _, _ in resize() }
    }

    /// Full-width "show more" bar under the summary, so the breakdown reads as
    /// content of this section rather than a hidden header disclosure.
    private var detailsToggle: some View {
        Button { expanded.toggle() } label: {
            HStack(spacing: 6) {
                Text(expanded ? "Hide details" : "Show trend, models & projects")
                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    .imageScale(.small)
            }
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 28)
            .background(.primary.opacity(0.04), in: Capsule())
            .overlay(Capsule().stroke(.primary.opacity(0.08)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(expanded ? "Hide usage details" : "Show usage details")
    }

    private func filter(_ title: String, selected: Bool, dot: Color? = nil,
                        flexible: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let dot { Circle().fill(dot).frame(width: 7, height: 7) }
                Text(title).pulseFont(size: 12, weight: selected ? .bold : .regular)
            }
            .padding(.horizontal, 9).frame(maxWidth: flexible ? .infinity : nil, minHeight: 23)
            .background(.primary.opacity(selected ? 0.13 : 0), in: Capsule())
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func metricButton(_ option: UsageMetric, amount: String, pricedOnly: Bool = false) -> some View {
        Button {
            metric = option
            expanded = true
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(option.rawValue).foregroundStyle(.secondary)
                    Spacer(minLength: 2)
                    if pricedOnly {
                        Text("Priced tokens only").pulseFont(size: 10).foregroundStyle(.secondary)
                    }
                    if expanded && option == metric { Image(systemName: "checkmark.circle.fill").foregroundStyle(.secondary) }
                }
                Text(amount).pulseFont(size: 17).minimumScaleFactor(0.7)
            }.frame(maxWidth: .infinity, alignment: .leading)
                .chartSurface()
                .overlay(RoundedRectangle(cornerRadius: 13).stroke(.primary.opacity(expanded && metric == option ? 0.26 : 0)))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(expanded && metric == option ? .isSelected : [])
    }
}

struct ChartColors {
    let colors: [AgentKind: Color]

    @MainActor
    init(appearance: AppearanceSettings) {
        self.colors = Dictionary(uniqueKeysWithValues: AgentKind.allCases.map { ($0, appearance.color(for: $0)) })
    }

    func color(for agent: AgentKind) -> Color {
        colors[agent] ?? RGBColor.default(for: agent).color
    }
}

extension View {
    func chartSurface() -> some View {
        padding(.horizontal, 13).padding(.vertical, 10)
            .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    }
}
