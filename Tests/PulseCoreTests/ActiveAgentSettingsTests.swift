import Testing

@testable import PulseCore

@MainActor
@Suite struct ActiveAgentSettingsTests {
    @Test func missingPreferenceDefaultsToAllAgents() {
        let defaults = ActiveAgentSettingsFixtures.makeDefaults()

        let settings = ActiveAgentSettings(defaults: defaults)

        #expect(settings.selection == .all)
        #expect(settings.activeAgents == [.claude, .codex, .gemini])
    }

    @Test(arguments: ["", "unknown", "CLAUDE"])
    func invalidPreferenceFallsBackToAllAgents(storedValue: String) {
        let defaults = ActiveAgentSettingsFixtures.makeDefaults()
        defaults.set(storedValue, forKey: "agents.activeSelection")

        let settings = ActiveAgentSettings(defaults: defaults)

        #expect(settings.selection == .all)
        #expect(settings.activeAgents == [.claude, .codex, .gemini])
        #expect(defaults.stringArray(forKey: "agents.enabled") == ["claude", "codex", "gemini"])
    }

    @Test func legacyBothPreferenceMigratesToAllAgents() {
        let defaults = ActiveAgentSettingsFixtures.makeDefaults()
        defaults.set("both", forKey: "agents.activeSelection")

        let settings = ActiveAgentSettings(defaults: defaults)

        #expect(settings.selection == .all)
        #expect(settings.activeAgents == [.claude, .codex, .gemini])
    }

    @Test(arguments: [
        ActiveAgentSelection.all,
        ActiveAgentSelection.claude,
        ActiveAgentSelection.codex,
        ActiveAgentSelection.gemini,
    ])
    func selectionPersistsAcrossReloads(selection: ActiveAgentSelection) {
        let defaults = ActiveAgentSettingsFixtures.makeDefaults()
        let settings = ActiveAgentSettings(defaults: defaults)

        settings.setSelection(selection)
        let reloaded = ActiveAgentSettings(defaults: defaults)

        #expect(reloaded.selection == selection)
        #expect(reloaded.activeAgents == selection.agents)
    }

    @Test func singleAgentSelectionsGateOtherAgents() {
        let settings = ActiveAgentSettings(defaults: ActiveAgentSettingsFixtures.makeDefaults())

        settings.setSelection(.claude)
        #expect(settings.isActive(.claude))
        #expect(!settings.isActive(.codex))
        #expect(!settings.isActive(.gemini))

        settings.setSelection(.codex)
        #expect(!settings.isActive(.claude))
        #expect(settings.isActive(.codex))
        #expect(!settings.isActive(.gemini))

        settings.setSelection(.gemini)
        #expect(!settings.isActive(.claude))
        #expect(!settings.isActive(.codex))
        #expect(settings.isActive(.gemini))
    }

    @Test func individualAgentTogglesKeepAtLeastOneActiveAndPersist() {
        let defaults = ActiveAgentSettingsFixtures.makeDefaults()
        let settings = ActiveAgentSettings(defaults: defaults)

        #expect(settings.setEnabled(false, for: .codex))
        #expect(settings.activeAgents == [.claude, .gemini])
        #expect(settings.canDisable(.claude))
        #expect(settings.canDisable(.gemini))

        #expect(settings.setEnabled(false, for: .claude))
        #expect(settings.activeAgents == [.gemini])
        #expect(!settings.canDisable(.gemini))
        #expect(!settings.setEnabled(false, for: .gemini))

        let reloaded = ActiveAgentSettings(defaults: defaults)
        #expect(reloaded.activeAgents == [.gemini])
    }
}

@Suite struct SelectionMonitorTests {
    @Test func disabledSourcesAreNotWatched() async {
        let monitor = SessionMonitor()
        let paths = await monitor.watchedPaths(for: [.claude])
        #expect(paths.count == 1)
        #expect(paths.first?.hasSuffix(".claude/sessions") == true)
        #expect(await monitor.watchedPaths(for: []).isEmpty)

        let geminiPaths = await monitor.watchedPaths(for: [.gemini])
        #expect(geminiPaths.contains { $0.hasSuffix(".gemini/tmp") })
        #expect(!geminiPaths.contains { $0.hasSuffix(".claude/sessions") })
    }

    @MainActor @Test func reactivationStartsQuietly() {
        let store = AgentStatusStore()
        let session = Session(id: "a", agent: .claude, project: "p", cli: false, state: .working)
        store.update(.claude, sessions: []) { _, _ in }
        store.restrict(to: [.codex])
        store.update(.claude, sessions: [session]) { _, _ in Issue.record("Replayed an existing session") }
        #expect(store.snapshots[.claude]?.state == .working)
    }
}
