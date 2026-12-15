import Foundation

enum ActivityNotice: String, CaseIterable {
    case started = "Started working"
    case finished = "Finished working"
    case attention = "Needs attention"

    static func changes(from old: Session?, to new: Session) -> [Self] {
        guard new.state != .unknown, old?.state != .unknown else { return [] }
        if new.state == .waiting { return old?.state == .waiting ? [] : [.attention] }
        let nextTurn = new.turn != nil && new.turn != old?.turn && (old?.turn != nil || old?.state == .idle)
        if new.state == .working {
            return old == nil || old?.state == .idle || nextTurn ? [.started] : []
        }
        guard !new.interrupted else { return [] }
        if nextTurn { return [.started, .finished] }
        return old?.state == .working || old?.state == .waiting ? [.finished] : []
    }
}

@MainActor
final class AgentStatusStore: ObservableObject {
    @Published private(set) var snapshots = Dictionary(uniqueKeysWithValues:
        AgentKind.allCases.map { ($0, AgentStatusSnapshot(agent: $0, sessions: [], available: false)) })
    private var initialized = Set<AgentKind>()

    func restrict(to agents: Set<AgentKind>) {
        initialized.formIntersection(agents)
        for agent in AgentKind.allCases where !agents.contains(agent) {
            snapshots[agent] = AgentStatusSnapshot(agent: agent, sessions: [], available: false)
        }
    }

    func update(_ agent: AgentKind, sessions: [Session], available: Bool = true, notify: (Session, ActivityNotice) -> Void) {
        let first = initialized.insert(agent).inserted
        let priorSnapshot = snapshots[agent]
        let old = priorSnapshot?.sessions ?? []
        var seen = Set<String>()
        let unique = sessions.filter { seen.insert($0.id).inserted }.sorted {
            if ($0.state == .idle) != ($1.state == .idle) { return $1.state == .idle }
            if $0.lastActivity != $1.lastActivity { return $0.lastActivity > $1.lastActivity }
            return ($0.project, $0.id) < ($1.project, $1.id)
        }
        guard old != unique || priorSnapshot?.available != available else { return }
        snapshots[agent] = AgentStatusSnapshot(agent: agent, sessions: unique, available: available)
        guard !first, priorSnapshot?.available == true, available else { return }
        let byID = Dictionary(uniqueKeysWithValues: old.map { ($0.id, $0) })
        for session in unique {
            let prior = byID[session.id]
            for change in ActivityNotice.changes(from: prior, to: session) {
                notify(session, change)
            }
        }
    }
}
