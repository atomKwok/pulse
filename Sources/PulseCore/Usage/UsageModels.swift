import Foundation

enum RefreshTrigger: Sendable {
    case automatic
    case manual
}

enum UsageWindowKind: String, Sendable {
    case fiveHour = "5h"
    case weekly = "Week"
    case opus = "Opus · Week"
    case sonnet = "Sonnet · Week"
    case individual = "Individual"
}

struct UsageWindow: Identifiable, Sendable, Equatable {
    let kind: UsageWindowKind
    var usedPercentage: Double?
    var resetsAt: Date?
    var message: String?

    var label: String? = nil
    var id: String { label ?? kind.rawValue }

    static func placeholder(_ kind: UsageWindowKind, message: String = "Loading…") -> UsageWindow {
        UsageWindow(kind: kind, usedPercentage: nil, resetsAt: nil, message: message)
    }
}

enum UsageSource: String, Sendable {
    case localTokens = "Local token logs"
    case client = "Local client"
    case desktop = "Desktop history"
    case session = "Session history"
    case cached = "Previous reading"
    case none = "Waiting for data"
}

struct AgentUsageSnapshot: Sendable, Equatable {
    let agent: AgentKind
    var fiveHour: UsageWindow
    var weekly: UsageWindow
    var detail: String?
    var additional: [UsageWindow] = []

    var source: UsageSource = .none
    var clientVersion: ClientVersion?
    var issue: PlanIssue?
    var measuredAt: Date?
    var tokenHistory: TokenHistory?
    var scanningHistory = false

    var windows: [UsageWindow] {
        ([fiveHour, weekly] + additional).filter { $0.usedPercentage != nil }
    }

    static func loading(_ agent: AgentKind) -> AgentUsageSnapshot {
        AgentUsageSnapshot(
            agent: agent,
            fiveHour: .placeholder(.fiveHour),
            weekly: .placeholder(.weekly),
            detail: nil
        )
    }

    static func failure(_ agent: AgentKind, message: String) -> AgentUsageSnapshot {
        AgentUsageSnapshot(
            agent: agent,
            fiveHour: UsageWindow(kind: .fiveHour, usedPercentage: nil, resetsAt: nil, message: message),
            weekly: UsageWindow(kind: .weekly, usedPercentage: nil, resetsAt: nil, message: message),
            detail: nil
        )
    }
}
