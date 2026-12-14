import Foundation

@MainActor
final class NotificationPreferences: ObservableObject {
    @Published private(set) var playsSounds: Bool

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.playsSounds = defaults.object(forKey: Keys.playsSounds) as? Bool ?? false
    }

    @discardableResult
    func setPlaysSounds(_ enabled: Bool) -> Bool {
        guard playsSounds != enabled else {
            return false
        }

        playsSounds = enabled
        defaults.set(enabled, forKey: Keys.playsSounds)
        return true
    }

    func enabled(_ event: ActivityNotice) -> Bool {
        defaults.object(forKey: "notifications." + event.rawValue) as? Bool ?? true
    }

    func set(_ event: ActivityNotice, enabled: Bool) {
        objectWillChange.send()
        defaults.set(enabled, forKey: "notifications." + event.rawValue)
    }

    private enum Keys {
        static let playsSounds = "notifications.playSounds"
    }
}
