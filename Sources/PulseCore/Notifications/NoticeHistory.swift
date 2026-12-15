import Foundation

struct NoticeHistory {
    private var latest: [String: (turn: String?, event: ActivityNotice, date: Date)] = [:]

    mutating func accept(key: String, turn: String?, event: ActivityNotice, now: Date = Date()) -> Bool {
        latest = latest.filter { now.timeIntervalSince($0.value.date) < 5 }
        if let previous = latest[key], previous.turn == turn, previous.event == event { return false }
        latest[key] = (turn, event, now)
        return true
    }

    static func relevant(_ notice: ActivityNotice, state: AgentState?) -> Bool {
        switch notice {
        case .attention: return state == .waiting
        case .finished: return state == .idle
        case .started: return state == .working
        }
    }

    static func title(_ session: Session, _ notice: ActivityNotice) -> String {
        // Desktop and CLI status files also return to idle on cancellation.
        let action = session.agent == .claude && notice == .finished ? "is idle" : notice.rawValue.lowercased()
        return session.agent.displayName + " " + action
    }

    static func body(_ session: Session, showProjects: Bool) -> String {
        guard showProjects, !session.project.isEmpty else { return session.source }
        return session.project + " · " + session.source
    }

    @MainActor static func destinations(_ agent: AgentKind, host: String?) -> [String] {
        let fallback = AgentAppLauncher.bundleIDCandidates(for: agent)
        guard let host, !host.isEmpty else { return fallback }
        return [host] + fallback.filter { $0 != host }
    }
}
