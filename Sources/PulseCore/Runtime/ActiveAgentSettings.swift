import Foundation

enum ActiveAgentSelection: String, CaseIterable, Identifiable, Sendable {
    case all
    case claude
    case codex
    case gemini

    /// Preserved alias for pre-Gemini callers and preferences.
    static let both: ActiveAgentSelection = .all

    init?(rawValue: String) {
        switch rawValue {
        case "all", "both":
            self = .all
        case "claude":
            self = .claude
        case "codex":
            self = .codex
        case "gemini":
            self = .gemini
        default:
            return nil
        }
    }

    var id: String { rawValue }

    var displayName: String {
        displayName(activeCount: AgentKind.allCases.count)
    }

    func displayName(activeCount: Int) -> String {
        switch self {
        case .all:
            return activeCount == 2 ? "Both" : "All"
        case .claude:
            return "Claude"
        case .codex:
            return "Codex"
        case .gemini:
            return "Gemini"
        }
    }

    var agents: [AgentKind] {
        switch self {
        case .all:
            return AgentKind.allCases
        case .claude:
            return [.claude]
        case .codex:
            return [.codex]
        case .gemini:
            return [.gemini]
        }
    }
}

@MainActor
final class ActiveAgentSettings: ObservableObject {
    @Published private(set) var enabledAgents: Set<AgentKind>

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        if let stored = defaults.stringArray(forKey: Keys.enabled) {
            let parsed = Set(stored.compactMap(AgentKind.init(rawValue:)))
            if !parsed.isEmpty {
                self.enabledAgents = parsed
                return
            }
        }

        if let stored = defaults.string(forKey: Keys.selection),
           let selection = ActiveAgentSelection(rawValue: stored) {
            self.enabledAgents = Set(selection.agents)
            persist()
        } else {
            self.enabledAgents = Set(AgentKind.allCases)
            persist()
        }
    }

    var activeAgents: [AgentKind] {
        AgentKind.allCases.filter { enabledAgents.contains($0) }
    }

    var selection: ActiveAgentSelection {
        if enabledAgents.count == 1, let only = enabledAgents.first {
            switch only {
            case .claude: return .claude
            case .codex: return .codex
            case .gemini: return .gemini
            }
        }
        return .all
    }

    func isActive(_ agent: AgentKind) -> Bool {
        enabledAgents.contains(agent)
    }

    func canDisable(_ agent: AgentKind) -> Bool {
        enabledAgents.count > 1 || !enabledAgents.contains(agent)
    }

    @discardableResult
    func setEnabled(_ enabled: Bool, for agent: AgentKind) -> Bool {
        if enabled {
            guard !enabledAgents.contains(agent) else { return false }
            enabledAgents.insert(agent)
        } else {
            guard enabledAgents.contains(agent), enabledAgents.count > 1 else { return false }
            enabledAgents.remove(agent)
        }
        persist()
        return true
    }

    @discardableResult
    func setSelection(_ selection: ActiveAgentSelection) -> Bool {
        let next = Set(selection.agents)
        guard enabledAgents != next else {
            return false
        }
        enabledAgents = next
        persist()
        return true
    }

    private func persist() {
        let ordered = activeAgents.map(\.rawValue)
        defaults.set(ordered, forKey: Keys.enabled)
        if ordered.count == 1 {
            defaults.set(ordered[0], forKey: Keys.selection)
        } else if ordered.count == AgentKind.allCases.count {
            defaults.set(ActiveAgentSelection.all.rawValue, forKey: Keys.selection)
        }
    }

    private enum Keys {
        static let selection = "agents.activeSelection"
        static let enabled = "agents.enabled"
    }
}
