import Foundation

@testable import PulseCore

enum ActiveAgentSettingsFixtures {
    static func makeDefaults() -> UserDefaults {
        UserDefaults(suiteName: "pulse-active-agents-\(UUID().uuidString)")!
    }
}
