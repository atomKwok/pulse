import Foundation

enum TokenPeriod: String, CaseIterable, Sendable {
    case today = "Today"
    case yesterday = "Yesterday"
    case week = "7D"
    case month = "30D"
    case quarter = "90D"

    var ages: Range<Int> {
        switch self {
        case .today: 0..<1
        case .yesterday: 1..<2
        case .week: 0..<7
        case .month: 0..<30
        case .quarter: 0..<TokenHistory.days
        }
    }

    var hourly: Bool { ages.count == 1 }
}

struct TokenHistory: Sendable, Equatable {
    static let days = 90
    var today = Calendar.current.startOfDay(for: Date())
    var incomplete = false
    var totals: [TokenPeriod: LocalTokenUsage] = [:]
    var daily: [Int: LocalTokenUsage] = [:]
    var hourly: [Int: [Int: LocalTokenUsage]] = [:]
    var models: [Int: [String: LocalTokenUsage]] = [:]
    var projects: [Int: [String: LocalTokenUsage]] = [:]

    mutating func include(_ tokens: LocalTokenUsage, daysAgo: Int, hour: Int = 0,
                          model: String? = nil, project: String? = nil) {
        guard (0..<Self.days).contains(daysAgo), tokens.total > 0 else { return }
        daily[daysAgo, default: .init()].add(tokens)
        if daysAgo < 2 { hourly[daysAgo, default: [:]][hour, default: .init()].add(tokens) }
        let modelLabel = Self.displayModel(model)
        let projectLabel = project.flatMap { $0.isEmpty ? nil : $0 } ?? "Unassigned"
        for period in TokenPeriod.allCases where period.ages.contains(daysAgo) {
            totals[period, default: .init()].add(tokens)
        }
        models[daysAgo, default: [:]][modelLabel, default: .init()].add(tokens)
        projects[daysAgo, default: [:]][projectLabel, default: .init()].add(tokens)
    }

    static func displayModel(_ id: String?) -> String {
        guard let id, !id.isEmpty else { return "Unknown" }
        let name = id.split(separator: "[").first.map(String.init) ?? id
        if name.hasPrefix("claude-") {
            let parts = name.dropFirst(7).split(separator: "-")
            if let family = parts.first {
                return ([family.capitalized] + [parts.dropFirst().joined(separator: ".")]).joined(separator: " ")
            }
        }
        if name.hasPrefix("gpt-") {
            let parts = name.dropFirst(4).split(separator: "-")
            if let version = parts.first {
                return (["GPT-" + version] + parts.dropFirst().map { $0.capitalized }).joined(separator: " ")
            }
        }
        if name.hasPrefix("gemini-") {
            let trimmed = name.replacingOccurrences(
                of: #"-(none|low|medium|high|xhigh|max)$"#,
                with: "",
                options: .regularExpression
            )
            let parts = trimmed.dropFirst(7).split(separator: "-")
            if !parts.isEmpty {
                return (["Gemini"] + parts.map { $0.first?.isNumber == true ? String($0) : $0.capitalized }).joined(separator: " ")
            }
        }
        return name
    }
}
