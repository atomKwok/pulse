import SwiftUI

enum PulseColors {
    static func pillStatusFill(for state: AgentState, brand: Color) -> Color {
        switch state {
        case .unknown: return .gray
        case .idle: return brand
        case .working: return Color(red: 0.12, green: 0.82, blue: 0.62)
        case .waiting: return Color(red: 1, green: 0.73, blue: 0.25)
        }
    }
}
