import Foundation

enum AgentState: String, Sendable {
    case idle = "Idle"
    case working = "Working"
    case waiting = "Needs attention"
    var displayName: String { rawValue }

    static func aggregate(_ states: [Self]) -> Self {
        if states.contains(.waiting) { return .waiting }
        return states.contains(.working) ? .working : .idle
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
    var source: String { cli ? "CLI" : "Desktop" }
}

struct AgentStatusSnapshot: Identifiable, Equatable {
    var agent: AgentKind
    var id: AgentKind { agent }
    var sessions: [Session]
    var state: AgentState { .aggregate(sessions.map(\.state)) }
}
