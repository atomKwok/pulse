import Testing

@testable import AgentPulseCore

@MainActor
@Suite struct NotificationPreferencesTests {
    @Test func missingPreferenceDefaultsToSilent() {
        let defaults = NotificationPreferencesFixtures.makeDefaults()

        let preferences = NotificationPreferences(defaults: defaults)

        #expect(!preferences.playsSounds)
        #expect(defaults.object(forKey: "notifications.playSounds") == nil)
    }

    @Test func changesApplyImmediatelyAndPersistAcrossReloads() {
        let defaults = NotificationPreferencesFixtures.makeDefaults()
        let preferences = NotificationPreferences(defaults: defaults)

        #expect(preferences.setPlaysSounds(true))
        #expect(preferences.playsSounds)
        #expect(!preferences.setPlaysSounds(true))
        #expect(NotificationPreferences(defaults: defaults).playsSounds)

        #expect(preferences.setPlaysSounds(false))
        #expect(!preferences.playsSounds)
        #expect(!NotificationPreferences(defaults: defaults).playsSounds)
    }
}

@MainActor @Suite struct ActivityNotificationTests {
    @Test func eventsAreEnabledSeparately() {
        let defaults = NotificationPreferencesFixtures.makeDefaults()
        let prefs = NotificationPreferences(defaults: defaults)
        for event in ActivityNotice.allCases {
            #expect(prefs.enabled(event))
        }
        prefs.set(.started, enabled: false)
        let next = NotificationPreferences(defaults: defaults)
        #expect(!next.enabled(.started))
        #expect(next.enabled(.finished))
        #expect(next.enabled(.attention))
    }

    @Test func shortTurnAndAbort() {
        var old = Session(id: "demo", agent: .codex, project: "example", cli: true, state: .idle, turn: "one")
        var new = old
        new.turn = "two"
        #expect(ActivityNotice.changes(from: old, to: new) == [.started, .finished])
        old.state = .working
        new.interrupted = true
        #expect(ActivityNotice.changes(from: old, to: new).isEmpty)
    }
}
