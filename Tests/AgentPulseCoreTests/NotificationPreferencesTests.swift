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

@MainActor @Suite struct NoticePolicyTests {
    @Test func resumedAndClosedSessionsInvalidatePendingAlerts() {
        #expect(!NoticeHistory.relevant(.attention, state: .working))
        #expect(!NoticeHistory.relevant(.started, state: nil))
        #expect(!NoticeHistory.relevant(.finished, state: .waiting))
        #expect(NoticeHistory.relevant(.attention, state: .waiting))
    }

    @Test func duplicateScope() {
        var history = NoticeHistory()
        let accepted = [
            history.accept(key: "a", turn: "1", event: .started),
            history.accept(key: "a", turn: "1", event: .started),
            history.accept(key: "b", turn: "1", event: .started),
            history.accept(key: "a", turn: "2", event: .started),
            history.accept(key: "a", turn: "2", event: .attention)
        ]
        #expect(accepted == [true, false, true, true, true])
    }

    @Test func privacyAndNeutralCompletion() {
        let session = Session(id: "1", agent: .claude, project: "secret", cli: true, state: .idle)
        let defaults = NotificationPreferencesFixtures.makeDefaults()
        NotificationPreferences(defaults: defaults).showProjects = false
        let saved = NotificationPreferences(defaults: defaults)
        #expect(NoticeHistory.body(session, showProjects: saved.showProjects) == "CLI")
        #expect(NoticeHistory.title(session, .finished).hasSuffix("is idle"))
    }

    @Test func hostPrecedesFallbackAndIsNotRepeated() {
        let apps = AgentAppLauncher.bundleIDCandidates(for: .codex)
        #expect(NoticeHistory.destinations(.codex, host: "terminal") == ["terminal"] + apps)
        #expect(NoticeHistory.destinations(.codex, host: apps.first) == apps)
        #expect(NoticeHistory.destinations(.codex, host: nil) == apps)
    }
}
