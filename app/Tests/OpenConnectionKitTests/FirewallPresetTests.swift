import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// Balanced and Strict: which one is on, choosing one as a single step, and who is left alone.
@MainActor struct FirewallPresetTests {
    private let clock = ManualClock()
    private let graph: AppGraph
    private var repository: RuleRepository { graph.store.repository }
    private var history: ChangeHistory { graph.history }

    init() { graph = AppGraph.testing(clock: clock) }

    @Test("the preset on is read from the settings, and other settings are the person's own")
    func presetIsReadFromTheSettings() {
        for preset in FirewallPreset.allCases {
            history.use(preset, in: repository)
            #expect(repository.preset == preset)
        }
        repository.settings.general.allowApplePrograms = false
        #expect(repository.preset == nil, "Strict without Apple's services is not Strict")
        repository.mode = .silentAllow
        #expect(repository.preset == .balanced, "everything gets through, so Apple's programs need no word of their own")
        repository.mode = .interactive
        #expect(repository.preset == nil)
    }

    @Test("Strict keeps the programs of Apple allowed, also when that was off")
    func strictKeepsAppleAllowed() {
        repository.settings.general.allowApplePrograms = false
        history.use(.strict, in: repository)
        #expect(repository.settings.general.allowApplePrograms)
        #expect(repository.mode == .silentDeny)
    }

    @Test("a preset is one step: Undo brings both settings back, Redo chooses it again")
    func presetIsOneStep() {
        repository.mode = .interactive
        repository.settings.general.allowApplePrograms = false
        history.use(.strict, in: repository)
        #expect(history.undoName == FirewallPreset.strict.stepName)
        #expect(history.said?.text == FirewallPreset.strict.news)
        history.undo()
        #expect(repository.mode == .interactive)
        #expect(!repository.settings.general.allowApplePrograms)
        #expect(history.undoName == nil, "one step, not two")
        history.redo()
        #expect(repository.preset == .strict)
    }

    @Test("a preset is not said to be on while the active profile decides about new apps otherwise")
    func presetWaitsForTheProfile() async throws {
        let backend = FakeBackend(profiles: [Profile(id: "cafe", name: "Café", mode: .silentAllow, priority: 0, networks: [])])
        await backend.chooseProfileBeforeSubscription("cafe")
        await graph.store.attach(backend)
        history.use(.strict, in: repository)
        #expect(repository.mode == .silentAllow, "the profile's own choice stays in force")
        #expect(history.said?.text == tr("%@ holds once the profile “%@” is off", FirewallPreset.strict.title, "Café"))
        history.use(.balanced, in: repository)
        #expect(history.said?.text == FirewallPreset.balanced.news, "here the profile says the same")
    }

    @Test("Undo leaves a mode that was chosen since")
    func undoLeavesAModeChosenSince() {
        history.use(.strict, in: repository)
        repository.mode = .silentAllow
        history.undo()
        #expect(repository.mode == .silentAllow)
    }

    @Test("a preset touches neither rules, lists, history, the filter nor Block Everything")
    func presetTouchesNothingElse() throws {
        try repository.add(domainRule(.deny, "a.example", id: "a"))
        repository.settings.general.blockAllTraffic = true
        repository.settings.monitor.recordHistory = false
        let before = (repository.policy.rules, repository.groups, repository.settings)
        for preset in FirewallPreset.allCases { history.use(preset, in: repository) }
        #expect(repository.policy.rules == before.0)
        #expect(repository.groups == before.1)
        #expect(repository.settings == before.2)
    }

    @Test("with rule editing locked nothing changes and the strip says why")
    func lockedEditingRefusesAPreset() {
        repository.settings.security.allowRuleEditing = false
        history.use(.strict, in: repository)
        #expect(repository.mode == .interactive)
        #expect(history.said?.text == errorText(StoreError.locked))
    }

    @Test("with settings locked, Strict does not switch a locked setting, and Balanced, which touches none, is chosen")
    func lockedSettingsRefuseStrict() {
        graph.store.settings.general.allowApplePrograms = false
        graph.store.settings.security.allowSettingsEditing = false
        graph.history.use(.strict, in: graph.store.repository)
        #expect(!graph.store.settings.general.allowApplePrograms)
        #expect(graph.store.mode != FirewallPreset.strict.mode)
        graph.history.use(.balanced, in: graph.store.repository)
        #expect(graph.store.mode == FirewallPreset.balanced.mode)
    }

    @Test("the lists that come with the app leave a Mac unused; a rule, a profile, a mode or a setting does not")
    func whatMakesAnInstallationUsed() throws {
        #expect(repository.isUnused)
        let list = RuleGroup(id: "ads", enabled: true, isBlocklist: true)
        var blocked = domainRule(.deny, "ads.example", id: "ad")
        blocked.groupID = list.id
        repository.policy = Policy(rules: [blocked], groups: [list])
        repository.settings.general.builtInBlocklistsInstalled = true
        #expect(repository.isUnused)

        repository.settings.dns.enabled.toggle()
        #expect(!repository.isUnused)
        repository.settings.dns.enabled.toggle()
        repository.settings.alert.timeoutEnabled.toggle()
        #expect(!repository.isUnused)
        repository.settings.alert.timeoutEnabled.toggle()
        repository.mode = .silentDeny
        #expect(!repository.isUnused)
        repository.mode = .silentAllow
        #expect(repository.isUnused, "a new service starts like this")
        _ = try graph.profiles.create(name: "Work")
        #expect(!repository.isUnused)
    }

    // MARK: chosen before the background service is there

    /// The mode of a service that started with `mode`, once the app is connected to it.
    private func attached(_ backend: FakeBackend, mode: OperationMode = .silentAllow) async -> OperationMode? {
        await backend.setPush(false)
        await backend.setMode(mode)
        await graph.store.attach(backend)
        await graph.store.flushRemote()
        return await backend.configuration.policy.mode
    }

    @Test("Strict chosen before the service was set up reaches a new service, as one step")
    func strictChosenBeforeTheServiceReachesIt() async {
        history.use(.strict, in: repository)
        let backend = FakeBackend()
        #expect(await attached(backend) == .silentDeny)
        #expect(repository.preset == .strict)
        history.undo()
        await graph.store.flushRemote()
        let mode = await backend.configuration.policy.mode
        #expect(mode == .silentAllow, "Undo reaches the service too")
        #expect(repository.preset == .balanced)
    }

    @Test("a service that holds rules or settings keeps its own")
    func usedServiceKeepsItsOwn() async throws {
        history.use(.strict, in: repository)
        #expect(await attached(FakeBackend(rules: [domainRule(.deny, "a.example", id: "a")])) == .silentAllow)
        #expect(repository.preset == .balanced)

        let other = AppGraph.testing(clock: ManualClock())
        other.history.use(.strict, in: other.store.repository)
        let configured = FakeBackend()
        await configured.setPush(false)
        await configured.setMode(.silentAllow)
        await configured.holdSettings(try SettingsEnvelope(settings: AppSettings(), groups: [:], rules: [:]).encoded())
        await other.store.attach(configured)
        await other.store.flushRemote()
        let applied = await configured.applied
        #expect(applied.isEmpty)
    }

    @Test("a service where someone chose Ask keeps it")
    func serviceThatAsksKeepsAsking() async {
        history.use(.strict, in: repository)
        #expect(await attached(FakeBackend(), mode: .interactive) == .interactive)
    }

    @Test("Balanced sends nothing: a new service starts that way, and a file that any program can write opens nothing")
    func balancedBeforeTheServiceSendsNothing() async {
        history.use(.balanced, in: repository)
        let backend = FakeBackend()
        _ = await attached(backend)
        let applied = await backend.applied
        #expect(applied.isEmpty)
    }
}

extension FakeBackend {
    fileprivate func setMode(_ mode: OperationMode) { configuration.policy.mode = mode }

    @Test("each level says the choice about new apps in the words of the picker", arguments: FirewallPreset.allCases)
    func levelNamesItsChoice(preset: FirewallPreset) {
        #expect(preset.newApps.hasSuffix(preset.mode.shortTitle))
    }
}
