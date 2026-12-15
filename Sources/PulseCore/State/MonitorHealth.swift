import Foundation

enum ActivitySource: String {
    case metadata = "Session metadata"
    case index = "Session index"
    case logs = "Session logs"
    case unavailable = "No readable source"
}

@MainActor
final class MonitorHealth: ObservableObject {
    @Published private(set) var sources: [AgentKind: ActivitySource] = [:]
    func update(_ value: [AgentKind: ActivitySource]) {
        if sources != value { sources = value }
    }
}

enum SafeDiagnostics {
    // Never forward an underlying error, account details, paths or session text.
    static func status(_ availability: UsageAvailability) -> String {
        switch availability {
        case .available: return "Available"
        case .loading: return "Checking"
        case .limitsUnavailable: return "Plan limits unavailable"
        case .missingAuth, .notLoggedIn, .sessionExpired: return "Sign-in required"
        case .notInstalled: return "Client missing"
        case .error: return "Check failed"
        }
    }

    static func summary(_ snapshot: AgentUsageSnapshot, activity: ActivitySource?, success: Date?,
                        historySuccess: Date? = nil) -> String {
        func timestamp(_ date: Date?) -> String {
            date?.formatted(date: .abbreviated, time: .shortened) ?? "Never"
        }
        let state = status(UsageAvailabilityClassifier.status(for: snapshot).availability)
        let source = snapshot.source == .none ? "" : " · " + snapshot.source.rawValue
        let tokens = snapshot.scanningHistory ? "Scanning" :
            snapshot.tokenHistory.map { $0.incomplete ? "Partial" : "Local token logs" } ?? "No readings"
        var lines = [
            snapshot.agent.displayName + " · CLI " + (snapshot.clientVersion?.value ?? "version unavailable"),
            "Activity — " + (activity?.rawValue ?? "Checking"),
            "Plan — " + state + source,
            "Last plan reading — " + timestamp(success),
            "Tokens — " + tokens + " · Last complete scan — " + timestamp(historySuccess)
        ]
        if let issue = snapshot.issue { lines.append("Client — " + issue.rawValue) }
        return lines.joined(separator: "\n")
    }
}
