import Foundation

/// One menu bar pill: an agent's two-letter label, its reported usage windows,
/// and the effective work state that colors the pill's left half.
struct MenuBarPill: Equatable, Sendable, Identifiable {
    let agent: AgentKind
    let label: String
    let usageText: String
    let state: AgentState

    var id: AgentKind { agent }
}

enum MenuBarPillBuilder {
    /// Formats a usage percentage as a plain integer, or "--" when no usage is
    /// available (not logged in, fetch failed, still loading).
    static func usageText(for usedPercentage: Double?) -> String {
        guard let usedPercentage, usedPercentage.isFinite, abs(usedPercentage) < 1e12 else {
            return "--"
        }
        return String(Int(usedPercentage))
    }

    /// The pill's right-half text: 5-hour and weekly usage as "5h/weekly",
    /// e.g. "0/56" or "56" when only weekly usage is available.
    static func combinedUsageText(fiveHour: Double?, weekly: Double?) -> String {
        let values = [fiveHour, weekly].compactMap { $0 }.map { usageText(for: $0) }
        return values.isEmpty ? "--" : values.joined(separator: "/")
    }

    static func effectiveState(agent: AgentKind, state: AgentState, hasUsage: Bool) -> AgentState {
        agent == .gemini && state == .unknown && hasUsage ? .idle : state
    }

    static func pill(
        agent: AgentKind,
        effectiveState: AgentState,
        fiveHour: Double?,
        weekly: Double?
    ) -> MenuBarPill {
        MenuBarPill(
            agent: agent,
            label: agent.pillLabel,
            usageText: combinedUsageText(fiveHour: fiveHour, weekly: weekly),
            state: effectiveState
        )
    }
}
