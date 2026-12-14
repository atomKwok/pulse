import Testing

@testable import AgentPulseCore

@MainActor
@Suite struct ActiveAgentSettingsTests {
    @Test func missingPreferenceDefaultsToBothAgents() {
        let defaults = ActiveAgentSettingsFixtures.makeDefaults()

        let settings = ActiveAgentSettings(defaults: defaults)

        #expect(settings.selection == .both)
        #expect(settings.activeAgents == [.claude, .codex])
    }

    @Test(arguments: ["", "unknown", "CLAUDE"])
    func invalidPreferenceFallsBackToBothAgents(storedValue: String) {
        let defaults = ActiveAgentSettingsFixtures.makeDefaults()
        defaults.set(storedValue, forKey: "agents.activeSelection")

        let settings = ActiveAgentSettings(defaults: defaults)

        #expect(settings.selection == .both)
        #expect(defaults.string(forKey: "agents.activeSelection") == "both")
    }

    @Test(arguments: [
        ActiveAgentSelection.both,
        ActiveAgentSelection.claude,
        ActiveAgentSelection.codex,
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

        settings.setSelection(.codex)
        #expect(!settings.isActive(.claude))
        #expect(settings.isActive(.codex))
    }
}

@Suite struct SelectionMonitorTests {
    @Test func disabledSourcesAreNotWatched() async {
        let monitor = SessionMonitor()
        let paths = await monitor.watchedPaths(for: [.claude])
        #expect(paths.count == 1)
        #expect(paths.first?.hasSuffix(".claude/sessions") == true)
        #expect(await monitor.watchedPaths(for: []).isEmpty)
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
