import Foundation

enum UsageMetric: String, Sendable {
    case value = "API value"
    case tokens = "Tokens"

    func amount(_ usage: LocalTokenUsage) -> Double {
        self == .value ? Double(usage.nanoUSD) / 1_000_000_000 : Double(usage.total)
    }

    func label(_ usage: LocalTokenUsage) -> String {
        if self == .tokens { return usage.total.formatted(.number.notation(.compactName).precision(.significantDigits(1...3))) }
        guard let value = usage.apiValue else { return "—" }
        let amount = value > 0 && value < 0.01 ? "<$0.01" : value.formatted(
            .currency(code: "USD").locale(Locale(identifier: "en_US")).precision(.fractionLength(value >= 10 ? 0 : 2)))
        return usage.pricedTokens < usage.total ? amount + "*" : amount
    }
}

struct TokenSplit: Equatable {
    var claude = LocalTokenUsage()
    var codex = LocalTokenUsage()
    var gemini = LocalTokenUsage()

    subscript(_ agent: AgentKind) -> LocalTokenUsage {
        get {
            switch agent {
            case .claude: claude
            case .codex: codex
            case .gemini: gemini
            }
        }
        set {
            switch agent {
            case .claude: claude = newValue
            case .codex: codex = newValue
            case .gemini: gemini = newValue
            }
        }
    }

    mutating func add(_ usage: LocalTokenUsage, for agent: AgentKind) {
        self[agent].add(usage)
    }

    var total: LocalTokenUsage {
        var combined = LocalTokenUsage()
        for agent in AgentKind.allCases {
            combined.add(self[agent])
        }
        return combined
    }
}

struct TokenReport {
    let period: TokenPeriod
    let metric: UsageMetric
    let today: Date
    let agents: [AgentKind]
    var total = TokenSplit()
    var days: [Int: TokenSplit] = [:]
    var hours: [Int: TokenSplit] = [:]
    var models: [String: TokenSplit] = [:]
    var projects: [String: TokenSplit] = [:]

    init(histories: [AgentKind: TokenHistory], period: TokenPeriod, metric: UsageMetric, now: Date = Date()) {
        self.period = period
        self.metric = metric
        let present = AgentKind.allCases.filter { histories[$0] != nil }
        self.agents = present.isEmpty ? AgentKind.allCases : present
        let calendar = Calendar.current
        today = calendar.startOfDay(for: now)
        // Providers refresh independently and may straddle local midnight.
        for (agent, history) in histories {
            let offset = calendar.dateComponents([.day], from: history.today, to: today).day ?? 0
            for (sourceAge, usage) in history.daily {
                let age = sourceAge + offset
                guard (0..<TokenHistory.days).contains(age) else { continue }
                days[age, default: TokenSplit()].add(usage, for: agent)
                guard period.ages.contains(age) else { continue }
                total.add(usage, for: agent)
                if period.hourly {
                    for (hour, count) in history.hourly[sourceAge] ?? [:] {
                        hours[hour, default: TokenSplit()].add(count, for: agent)
                    }
                }
                for (name, count) in history.models[sourceAge] ?? [:] {
                    models[name, default: TokenSplit()].add(count, for: agent)
                }
                for (name, count) in history.projects[sourceAge] ?? [:] {
                    projects[name, default: TokenSplit()].add(count, for: agent)
                }
            }
        }
    }

    var trend: [TokenSplit] {
        if period.hourly { return (0..<24).map { hours[$0] ?? TokenSplit() } }
        return period.ages.reversed().map { days[$0] ?? TokenSplit() }
    }

    var activeDays: Int { period.ages.filter { days[$0] != nil }.count }

    var busiest: Int? {
        period.ages.filter { days[$0].map { metric.amount($0.total) > 0 } == true }
            .max { metric.amount(days[$0, default: TokenSplit()].total) < metric.amount(days[$1, default: TokenSplit()].total) }
    }

    func top(_ groups: [String: TokenSplit]) -> [(key: String, value: TokenSplit)] {
        Array(groups.sorted { lhs, rhs in
            let left = metric.amount(lhs.value.total), right = metric.amount(rhs.value.total)
            return left == right ? lhs.key < rhs.key : left > right
        }.prefix(3))
    }

    func date(_ age: Int) -> Date {
        Calendar.current.date(byAdding: .day, value: -age, to: today) ?? today
    }

    func axis(_ index: Int) -> String {
        if period.hourly { return String(format: "%02d:00", index) }
        return date(period.ages.upperBound - 1 - index).formatted(.dateTime.month(.abbreviated).day())
    }
}
