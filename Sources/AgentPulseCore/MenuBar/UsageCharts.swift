import SwiftUI

@MainActor private func chartTitle(_ title: String, _ symbol: String) -> some View {
    HStack(spacing: 5) {
        Image(systemName: symbol).foregroundStyle(.secondary)
        Text(title).agentPulseFont(size: 13, weight: .bold)
    }
}

struct UsageTrend: View {
    let report: TokenReport
    let palette: ChartColors
    @State private var hover: Int?

    var body: some View {
        let points = report.trend
        let peak = points.map { report.metric.amount($0.total) }.max() ?? 0
        VStack(spacing: 5) {
            HStack {
                chartTitle("Trend", "chart.bar.fill")
                Spacer()
                if let hover, points.indices.contains(hover) {
                    Text(report.axis(hover) + " · " + report.metric.label(points[hover].total))
                        .monospacedDigit()
                } else {
                    Text(report.period.hourly ? "Hourly" : "Daily").foregroundStyle(.secondary)
                }
            }
            HStack(alignment: .bottom, spacing: points.count > 40 ? 1 : 2) {
                ForEach(points.indices, id: \.self) { index in
                    let point = points[index]
                    let first = report.metric.amount(point.claude)
                    let second = report.metric.amount(point.codex)
                    let height = peak > 0 ? 44 * (first + second) / peak : 0
                    VStack(spacing: 0) {
                        if second > 0 { palette.codex }
                        if first > 0 {
                            palette.claude.frame(height: max(height, 3) * first / (first + second))
                        }
                        if first + second == 0 { Color.primary.opacity(0.1) }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: first + second > 0 ? max(height, 3) : 2)
                    .clipShape(RoundedRectangle(cornerRadius: 2))
                    .opacity(hover == nil || hover == index ? 1 : 0.53)
                    .frame(height: 45, alignment: .bottom)
                    .contentShape(Rectangle())
                    .onHover { over in
                        if over { hover = index } else if hover == index { hover = nil }
                    }
                    .help("Claude · " + report.metric.label(point.claude) + "    Codex · " + report.metric.label(point.codex))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(report.axis(index) + " · " + report.metric.label(point.total))
                }
            }
            .frame(height: 45)
            .onChange(of: report.period) { _, _ in hover = nil }
            .overlay {
                if peak == 0 {
                    Text(report.total.total.total == 0 ? "No activity in this period" : "No matching prices")
                        .foregroundStyle(.secondary)
                }
            }
            HStack {
                Text(report.axis(0))
                Spacer()
                Text(report.axis(points.count / 2))
                Spacer()
                Text(report.axis(points.count - 1))
            }.agentPulseFont(size: 10).foregroundStyle(.secondary)
        }.chartSurface()
    }
}

struct UsageRanking: View {
    let title: String
    let symbol: String
    let report: TokenReport
    let groups: [String: TokenSplit]
    let palette: ChartColors

    var body: some View {
        let rows = report.top(groups)
        let peak = rows.first.map { report.metric.amount($0.value.total) } ?? 0
        VStack(alignment: .leading, spacing: 5) {
            chartTitle(title, symbol)
            if rows.isEmpty {
                Text("No activity").foregroundStyle(.secondary)
            }
            ForEach(rows, id: \.key) { row in
                HStack(spacing: 5) {
                    Text(row.key).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
                    let first = report.metric.amount(row.value.claude)
                    let second = report.metric.amount(row.value.codex)
                    HStack(spacing: 0) {
                        if first > 0 { palette.claude.frame(width: 37 * first / peak) }
                        if second > 0 { palette.codex.frame(width: 37 * second / peak) }
                    }
                    .clipShape(Capsule())
                    .frame(width: 37, height: 5, alignment: .leading)
                    Text(report.metric.label(row.value.total)).foregroundStyle(.secondary)
                        .monospacedDigit().minimumScaleFactor(0.7).frame(width: 46, alignment: .trailing)
                }
                .agentPulseFont(size: 11)
                .help(row.key + " · " + row.value.total.total.formatted() + " tokens · " + row.value.total.apiValueLabel)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 74, maxHeight: 74, alignment: .topLeading)
        .chartSurface()
    }
}

struct UsageActivity: View {
    let report: TokenReport

    var body: some View {
        let peak = report.busiest.flatMap { report.days[$0] }.map { report.metric.amount($0.total) } ?? 0
        VStack(spacing: 7) {
            HStack {
                chartTitle("Activity", "square.grid.3x3.fill")
                Text(TokenPeriod.quarter.rawValue).foregroundStyle(.secondary).agentPulseFont(size: 10)
                    .help("Each square is one of the last 90 days, including today. Days outside the selected period are dimmed.")
                Spacer()
            }
            HStack(spacing: 16) {
                grid(peak)
                VStack(spacing: 7) {
                    stat("Active days", String(report.activeDays))
                    stat("Busiest day", busiestLabel)
                    stat("Daily average", average)
                }.agentPulseFont(size: 11)
            }
        }.chartSurface()
    }

    private var busiestLabel: String {
        guard let age = report.busiest, let value = report.days[age] else { return "—" }
        return report.date(age).formatted(.dateTime.month(.abbreviated).day()) + " · " + report.metric.label(value.total)
    }

    private var average: String {
        let total = report.total.total
        if report.metric == .value && total.apiValue == nil { return "—" }
        let amount = report.metric.amount(total) / Double(report.period.ages.count)
        return report.metric == .tokens ? Int(amount.rounded()).formatted(.number.notation(.compactName)) :
            amount.formatted(.currency(code: "USD").locale(Locale(identifier: "en_US")))
    }

    private func stat(_ name: String, _ value: String) -> some View {
        HStack(spacing: 3) {
            Text(name).foregroundStyle(.secondary)
            Spacer(minLength: 2)
            Text(value).agentPulseFont(size: 11, weight: .bold).minimumScaleFactor(0.8)
        }
    }

    private func grid(_ peak: Double) -> some View {
        let calendar = Calendar.current
        let offset = (calendar.component(.weekday, from: report.date(TokenHistory.days - 1)) - calendar.firstWeekday + 7) % 7
        return HStack(spacing: 2) {
            ForEach(0..<((offset + TokenHistory.days + 6) / 7), id: \.self) { week in
                VStack(spacing: 2) {
                    ForEach(0..<7, id: \.self) { weekday in
                        let age = TokenHistory.days - 1 + offset - (week * 7 + weekday)
                        let value = report.days[age] ?? TokenSplit()
                        let amount = report.metric.amount(value.total)
                        let selected = report.period.ages.contains(age)
                        let intensity = amount > 0 && peak > 0 ? 0.24 + 0.76 * sqrt(min(1, amount / peak)) : 0.09
                        let background = amount > 0 ? 0.14 : 0.035
                        RoundedRectangle(cornerRadius: 2)
                            .fill(.primary.opacity(selected ? intensity : background))
                            .frame(width: 9, height: 9)
                            .opacity((0..<TokenHistory.days).contains(age) ? 1 : 0)
                            .help(report.date(age).formatted(.dateTime.month().day()) + " · " + report.metric.label(value.total))
                            .accessibilityHidden(!selected)
                    }
                }
            }
        }
    }
}
