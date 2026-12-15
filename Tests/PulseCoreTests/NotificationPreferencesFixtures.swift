import Foundation

@testable import PulseCore

enum NotificationPreferencesFixtures {
    static func makeDefaults() -> UserDefaults {
        UserDefaults(suiteName: "pulse-notification-preferences-\(UUID().uuidString)")!
    }
}
