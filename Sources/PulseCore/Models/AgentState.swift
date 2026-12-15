import Foundation

enum AgentState: String, Sendable {
    case unknown = "Unknown"
    case idle = "Idle"
    case working = "Working"
    case waiting = "Needs attention"
    var displayName: String { rawValue }

    static func aggregate(_ states: [Self]) -> Self {
        if states.contains(.waiting) { return .waiting }
        if states.contains(.working) { return .working }
        return states.contains(.unknown) ? .unknown : .idle
    }
}

struct Session: Equatable, Identifiable, Sendable {
    let id: String
    let agent: AgentKind
    let project: String
    let cli: Bool
    var pid: Int32?
    var state: AgentState
    var turn: String?
    var interrupted = false
    var projectName: String?
    var sessionName: String?
    var lastActivity: TimeInterval = 0
    var source: String { cli ? "CLI" : "Desktop" }

    var displayName: String? {
        [projectName, sessionName].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty && $0.caseInsensitiveCompare(project) != .orderedSame }
    }

    var rowLabel: String {
        [project.isEmpty ? "Untitled" : project, source, displayName].compactMap { $0 }.joined(separator: " · ")
    }
}

struct AgentStatusSnapshot: Identifiable, Equatable {
    var agent: AgentKind
    var id: AgentKind { agent }
    var sessions: [Session]
    var available = true
    var state: AgentState {
        let result = AgentState.aggregate(sessions.map(\.state))
        return !available && result == .idle ? .unknown : result
    }
}
