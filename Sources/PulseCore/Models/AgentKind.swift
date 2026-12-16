import Foundation

enum AgentKind: String, CaseIterable, Codable, Identifiable, Sendable {
    case claude
    case codex
    case gemini

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .claude:
            return "Claude Code"
        case .codex:
            return "Codex"
        case .gemini:
            return "Gemini"
        }
    }

    var shortName: String {
        switch self {
        case .claude:
            return "C"
        case .codex:
            return "X"
        case .gemini:
            return "G"
        }
    }

    /// Two-letter label shown in the menu bar pill.
    var pillLabel: String {
        switch self {
        case .claude:
            return "Cl"
        case .codex:
            return "Cx"
        case .gemini:
            return "Ge"
        }
    }
}

