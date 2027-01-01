import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import Testing

@testable import PolicyService

/// `removeEndedRules`: temporary rules leave the saved list when they are over, without the app. macOS numbers login sessions from the
/// start again after a restart, so an "until logout" rule of the last boot matched the first login of this one until it was deleted.
extension ConfigurationServiceTests {
    private func rule(_ id: String, _ lifetime: Lifetime?) -> Rule {
        var rule = Rule(id: id, action: .allow, destination: Destination(.any))
        rule.lifetime = lifetime
        return rule
    }

    /// `now` of the fixture is second 1000.
    private var temporary: Configuration {
        Configuration(
            policy: Policy(rules: [
                rule("forever", nil), rule("past", Lifetime(.untilDate, deadline: Date(timeIntervalSince1970: 999))),
                rule("future", Lifetime(.untilDate, deadline: Date(timeIntervalSince1970: 1_001))),
                rule("logout", Lifetime(.untilLogout, token: "audit-session:100001")),
                rule("this-boot", Lifetime(.untilRestart, token: "boot:B")), rule("last-boot", Lifetime(.untilRestart, token: "boot:A")),
                rule("running", Lifetime(.untilProcessExit, token: "alive")), rule("quit", Lifetime(.untilProcessExit, token: "dead"))
            ]))
    }
    private var liveness: ScriptedLiveness { ScriptedLiveness(["alive": true, "dead": false]) }

    private func savedIDs(_ fixture: Fixture) async throws -> [String] {
        let stored = try await fixture.store.load()
        return try #require(stored).configuration.policy.rules.map(\.id)
    }

    @Test("after a restart every rule of the last boot's sessions and programs is deleted, for good")
    func afterARestartTheRulesOfTheLastBootAreDeleted() async throws {
        let fixture = try await fixture(temporary)
        let removed = await fixture.service.removeEndedRules(bootID: "boot:B", liveness: liveness)
        #expect(removed == ["last-boot", "logout", "past", "quit", "running"])
        #expect(try await savedIDs(fixture) == ["forever", "future", "this-boot"])
        #expect(await fixture.service.currentPolicy().rules.map(\.id) == ["forever", "future", "this-boot"])
    }

    @Test("later in the same boot a logout rule stays and a rule for a program that quit goes")
    func laterInTheSameBootOnlyWhatReallyEndedGoes() async throws {
        let fixture = try await fixture()
        #expect(await fixture.service.removeEndedRules(bootID: "boot:B", liveness: liveness) == [])
        let revision = await fixture.service.revisions().revision
        let operations = temporary.policy.rules.map { ConfigurationOperation.upsertRule($0) }
        _ = try await fixture.service.apply(ConfigurationChange(expectedRevision: revision, operations: operations), as: administrator())
        #expect(await fixture.service.removeEndedRules(bootID: "boot:B", liveness: liveness) == ["last-boot", "past", "quit"])
        #expect(try await savedIDs(fixture) == ["global", "forever", "future", "logout", "this-boot", "running"])
        #expect(await fixture.service.removeEndedRules(bootID: "boot:C", liveness: liveness) == ["logout", "running", "this-boot"])
    }

    @Test("a program that cannot be checked keeps its rule")
    func aProgramThatCannotBeCheckedKeepsItsRule() {
        let policy = Policy(rules: [rule("unknown", Lifetime(.untilProcessExit, token: "?"))])
        #expect(ConfigurationEdits.endedRuleIDs(in: policy, at: now, bootID: "boot:B", sameBoot: true) { _ in false }.isEmpty)
    }

    @Test("rules that cannot be deleted from the file are gone from memory and deleted at the next start")
    func rulesThatCannotBeSavedAreGoneFromMemory() async throws {
        let fixture = try await fixture(temporary)
        #expect(chmod(fixture.directory.path, 0o500) == 0)
        defer { chmod(fixture.directory.path, 0o700) }
        #expect(await fixture.service.removeEndedRules(bootID: "boot:B", liveness: liveness).count == 5)
        #expect(await fixture.service.currentPolicy().rules.map(\.id) == ["forever", "future", "this-boot"])
        #expect(try await savedIDs(fixture).count == 8)
    }

    @Test("a first clean-up that cannot be saved spares the rules made after it, also once the disk has room again")
    func aFirstCleanupThatCannotBeSavedSparesTheRulesMadeAfterIt() async throws {
        let fixture = try await fixture(temporary)
        #expect(chmod(fixture.directory.path, 0o500) == 0)
        defer { chmod(fixture.directory.path, 0o700) }
        #expect(await fixture.service.removeEndedRules(bootID: "boot:B", liveness: liveness).count == 5)
        #expect(await fixture.service.removeEndedRules(bootID: "boot:B", liveness: liveness) == [])
        #expect(chmod(fixture.directory.path, 0o700) == 0)

        let revision = await fixture.service.revisions().revision
        let made = [
            rule("new-logout", Lifetime(.untilLogout, token: "audit-session:100001")), rule("new-running", Lifetime(.untilProcessExit, token: "alive"))
        ]
        _ = try await fixture.service.apply(
            ConfigurationChange(expectedRevision: revision, operations: made.map { .upsertRule($0) }), as: administrator())
        #expect(await fixture.service.removeEndedRules(bootID: "boot:B", liveness: liveness) == [])
        #expect(try await savedIDs(fixture) == ["forever", "future", "this-boot", "new-logout", "new-running"])

        // The change saved the whole configuration, so the boot is on record now and a restarted service spares them too.
        let state = EncryptedSettingsStore(
            url: fixture.directory.appendingPathComponent("state.enc"), keys: keys, keyIdentifier: "k1", format: EncryptedSettingsStore.stateFormat)
        let saved = try #require(try await state.load())
        #expect(try WireCoding.decoder.decode(ServiceState.self, from: saved.data).bootID == "boot:B")
    }

    private func replace(with configuration: Configuration, in fixture: Fixture) async throws {
        let revision = await fixture.service.revisions().revision
        _ = try await fixture.service.apply(ConfigurationChange(expectedRevision: revision, operations: [.replaceConfiguration(configuration)]), as: .internal)
    }
    /// Whether a connection of the login session that is on now is let through without a question.
    private func passes(_ id: String, _ fixture: Fixture) async throws -> Bool {
        guard case .decided(let decision) = try await fixture.coordinator.evaluate(flow(id), principal: principal) else { return false }
        return decision.action == .allow
    }

    @Test("a file from before a restart does not bring an ended logout rule back for the new login with the same number")
    func aFileDoesNotBringALogoutRuleBack() async throws {
        let old = Configuration(policy: Policy(rules: [rule("logout", Lifetime(.untilLogout, token: principal.sessionID))]))
        let fixture = try await fixture(old)
        #expect(await fixture.service.removeEndedRules(bootID: "boot:B", liveness: liveness) == ["logout"])
        try await replace(with: old, in: fixture)
        #expect(try await !passes("after", fixture))
        #expect(await fixture.service.removeEndedRules(bootID: "boot:B", liveness: liveness) == ["logout"], "it is over")
    }

    @Test("a logout rule of this login goes on when everything is replaced and when a copy of today is restored")
    func aLogoutRuleOfThisLoginGoesOn() async throws {
        let fixture = try await fixture(Configuration(policy: Policy(rules: [])))
        #expect(await fixture.service.removeEndedRules(bootID: "boot:B", liveness: liveness) == [])
        let made = rule("made", Lifetime(.untilLogout, token: principal.sessionID))
        let revision = await fixture.service.revisions().revision
        _ = try await fixture.service.apply(ConfigurationChange(expectedRevision: revision, operations: [.upsertRule(made)]), as: administrator())
        let copy = await fixture.service.currentConfiguration().configuration
        try await replace(with: copy, in: fixture)
        #expect(try await passes("replaced", fixture))
        try await replace(with: Configuration(policy: Policy(rules: [])), in: fixture)
        #expect(try await !passes("gone", fixture))
        try await replace(with: copy, in: fixture)
        #expect(try await passes("restored", fixture))
        var more = made
        more.id = "more"
        var all = copy
        all.policy.rules = RuleList([more])
        let last = await fixture.service.revisions().revision
        let together = ConfigurationChange(expectedRevision: last, operations: [.upsertRule(more), .replaceConfiguration(all)])
        _ = try await fixture.service.apply(together, as: administrator())
        #expect(try await passes("together", fixture), "made and replaced in one change")
        #expect(await fixture.service.removeEndedRules(bootID: "boot:B", liveness: liveness) == [])
    }

    /// The service of `fixture` started again on its files, as after an update, in a Mac that kept running.
    private func restarted(_ fixture: Fixture) async throws -> Fixture {
        func file(_ name: String, _ format: String = EncryptedSettingsStore.settingsFormat) -> EncryptedSettingsStore {
            EncryptedSettingsStore(url: fixture.directory.appendingPathComponent(name), keys: keys, keyIdentifier: "k1", format: format)
        }
        let store = EncryptedConfigurationStore(url: fixture.directory.appendingPathComponent("configuration.enc"), keys: keys)
        let loaded = try #require(try await store.load())
        let coordinator = try PolicyCoordinator(
            policy: try ConfigurationProjection.effectivePolicy(configuration: loaded.configuration, activeProfileID: nil),
            clock: ManualClock(now: now), appleVerifier: ScriptedApple(), ancestry: ScriptedAncestry(chains: [:]))
        let service = try await ConfigurationService(
            store: store, settingsStore: file("settings.enc"), keyIdentifier: "k1", loaded: loaded, activeProfileID: nil, coordinator: coordinator,
            stateStore: file("state.enc", EncryptedSettingsStore.stateFormat))
        return Fixture(service: service, coordinator: coordinator, store: store, settings: fixture.settings, directory: fixture.directory)
    }

    @Test("a deleted logout rule of this login comes back with a copy after the service restarted, not after the Mac did", arguments: [Action.allow, .deny])
    func aDeletedLogoutRuleOutlivesTheService(action: Action) async throws {
        var fixture = try await fixture(Configuration(policy: Policy(rules: [])))
        #expect(await fixture.service.removeEndedRules(bootID: "boot:B", liveness: liveness) == [])
        var made = rule("made", Lifetime(.untilLogout, token: principal.sessionID))
        made.action = action
        let revision = await fixture.service.revisions().revision
        _ = try await fixture.service.apply(ConfigurationChange(expectedRevision: revision, operations: [.upsertRule(made)]), as: administrator())
        let copy = await fixture.service.currentConfiguration().configuration
        try await replace(with: Configuration(policy: Policy(rules: [])), in: fixture)
        func answer(_ id: String) async throws -> Action? {
            guard case .decided(let decision) = try await fixture.coordinator.evaluate(flow(id), principal: principal) else { return nil }
            return decision.action
        }

        fixture = try await restarted(fixture)
        #expect(await fixture.service.removeEndedRules(bootID: "boot:B", liveness: liveness) == [])
        try await replace(with: copy, in: fixture)
        #expect(try await answer("same boot") == action)

        try await replace(with: Configuration(policy: Policy(rules: [])), in: fixture)
        fixture = try await restarted(fixture)
        #expect(await fixture.service.removeEndedRules(bootID: "boot:C", liveness: liveness) == [])
        try await replace(with: copy, in: fixture)
        #expect(try await answer("next boot") == nil, "its login is over, whatever number the new one has")
        fixture = try await restarted(fixture)
        #expect(await fixture.service.removeEndedRules(bootID: "boot:C", liveness: liveness) == ["made"])
    }

    @Test("the boot token names this boot and stays the same")
    func theBootTokenNamesThisBoot() {
        #expect(UUID(uuidString: String(BootIdentity.current().dropFirst("boot:".count))) != nil)
        #expect(BootIdentity.current() == BootIdentity.current())
    }
}
