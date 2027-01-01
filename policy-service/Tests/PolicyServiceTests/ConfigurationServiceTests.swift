import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import SharedTestSupport
import Testing

@testable import PolicyService

/// Revisions, serialization and the authorization matrix of `ConfigurationService`, called directly with a `ConfigurationActor`
/// (what `AgentEndpoint` passes for a pinned connection).
struct ConfigurationServiceTests {
    private let scratch = ScratchFolder("service")
    let me: UInt32 = 501
    let keys = StaticKeys()
    let now = Date(timeIntervalSince1970: 1_000)

    struct Fixture {
        let service: ConfigurationService
        let coordinator: PolicyCoordinator
        let store: EncryptedConfigurationStore
        let settings: EncryptedSettingsStore
        let directory: URL
    }

    /// A service over fresh stores. `savedSettings` is written to the settings file before the service starts.
    func fixture(
        _ configuration: Configuration? = nil, savedSettings: String? = nil, observer: (any DecisionObserver)? = nil, clock: ManualClock? = nil
    ) async throws -> Fixture {
        let directory = try scratch.privateDirectory()
        let store = EncryptedConfigurationStore(url: directory.appendingPathComponent("configuration.enc"), keys: keys)
        let initial =
            configuration
            ?? Configuration(
                policy: Policy(rules: [Rule(id: "global", action: .deny, destination: Destination(.ip, "192.0.2.9"))], groups: [RuleGroup(id: "g")]),
                profiles: [Profile(id: "work", name: "Work")])
        _ = try await store.save(initial, keyIdentifier: "k1", expectedRevision: nil)
        let settings = EncryptedSettingsStore(url: directory.appendingPathComponent("settings.enc"), keys: keys, keyIdentifier: "k1")
        if let savedSettings { _ = try await settings.save(Data(savedSettings.utf8), expectedRevision: nil) }
        let state = EncryptedSettingsStore(
            url: directory.appendingPathComponent("state.enc"), keys: keys, keyIdentifier: "k1", format: EncryptedSettingsStore.stateFormat)
        let stored = try await store.load()
        let loaded = try #require(stored)
        let coordinator = try PolicyCoordinator(
            policy: try ConfigurationProjection.effectivePolicy(configuration: loaded.configuration, activeProfileID: nil),
            clock: clock ?? ManualClock(now: now), observer: observer, appleVerifier: ScriptedApple(), ancestry: ScriptedAncestry(chains: [:]))
        let service = try await ConfigurationService(
            store: store, settingsStore: settings, keyIdentifier: "k1", loaded: loaded, activeProfileID: nil, coordinator: coordinator, stateStore: state)
        return Fixture(service: service, coordinator: coordinator, store: store, settings: settings, directory: directory)
    }

    func administrator(_ origin: ClientOrigin = .direct) -> ConfigurationActor { ConfigurationActor(userID: me, isAdministrator: true, origin: origin) }

    func standard(_ origin: ClientOrigin = .direct) -> ConfigurationActor { ConfigurationActor(userID: me, isAdministrator: false, origin: origin) }

    func settingsJSON(_ security: String) -> String { #"{"schema":1,"settings":{"security":{\#(security)}}}"# }

    func turnOn(_ fixture: Fixture, _ security: String) async throws {
        let current = await fixture.service.settings().revision
        _ = try await fixture.service.updateSettings(SettingsChange(expectedRevision: current, data: Data(settingsJSON(security).utf8)))
    }

    func error(_ body: () async throws -> Void) async -> ServiceError? {
        do {
            try await body()
            return nil
        } catch { return error as? ServiceError ?? .storageFailure }
    }

    func flow(_ id: String) -> Flow {
        var result = Flow(
            id: id, process: ProcessIdentity(path: "/usr/bin/curl", instanceID: "audit-token:x"), userID: me, direction: .outgoing, transport: .tcp,
            remoteAddress: "203.0.113.9", remotePort: 443, timestamp: now)
        result.loginSessionID = "session-A"
        return result
    }

    var principal: AgentPrincipal { AgentPrincipal(userID: me, sessionID: "session-A") }

    /// Stops the coordinator from inside the user's answer, the moment the answer is final and before the rule is saved and applied.
    final class StopOnUserResponse: DecisionObserver, @unchecked Sendable {
        var coordinator: PolicyCoordinator?
        func decisionMade(_ event: DecisionEvent) {
            guard event.source == .userResponse else { return }
            coordinator?.assumeIsolated { $0.stop() }
        }
    }

    /// Pins invariants.md X18 and M31: a stale revision is refused with the current one before authorization, for every write that takes one.
    @Test("stale revisions are refused for every write that takes one")
    func staleRevisionsAreRefusedForEveryWriteThatTakesOne() async throws {
        let f = try await fixture()
        let rule = Rule(id: "new", action: .allow, destination: Destination(.ip, "192.0.2.1"))
        _ = try await f.service.apply(ConfigurationChange(expectedRevision: 1, operations: [.upsertRule(rule)]), as: administrator())
        let stale = ConfigurationChange(expectedRevision: 1, operations: [.deleteRule(id: "new")])
        let conflict = await error { _ = try await f.service.apply(stale, as: self.administrator()) }
        #expect(conflict == .revisionConflict(current: 2))
        // Before authorization: a standard user who could not make this change at all still learns the current revision.
        let replace = ConfigurationChange(expectedRevision: 1, operations: [.replaceConfiguration(Configuration(policy: Policy(rules: [])))])
        let early = await error { _ = try await f.service.apply(replace, as: self.standard()) }
        #expect(early == .revisionConflict(current: 2))
        let current = ConfigurationChange(expectedRevision: 2, operations: [.replaceConfiguration(Configuration(policy: Policy(rules: [])))])
        let refused = await error { _ = try await f.service.apply(current, as: self.standard()) }
        #expect(refused == .unauthorized, "a whole-configuration replacement needs an administrator or global editing")
        // Re-encryption takes the configuration revision too.
        let recrypt = await error { _ = try await f.service.recrypt(RecryptRequest(expectedRevision: 1, newKeyIdentifier: "k2"), as: self.administrator()) }
        #expect(recrypt == .revisionConflict(current: 2))
        // Settings have their own revision.
        let settings = await error {
            _ = try await f.service.updateSettings(SettingsChange(expectedRevision: 5, data: Data("{}".utf8)), as: self.administrator())
        }
        #expect(settings == .revisionConflict(current: 0))
        // Nothing was saved by the refused calls.
        let saved = try await f.store.load()
        #expect(saved?.revision == 2)
        #expect(Set(saved?.configuration.policy.rules.map(\.id) ?? []) == ["global", "new"])
    }

    /// Pins invariants.md X19: the revision after each saving path; a profile switch saves nothing.
    @Test("the revision moves by one for every saved change")
    func theRevisionMovesByOneForEverySavedChange() async throws {
        let f = try await fixture()
        let start = await f.service.revisions().revision
        #expect(start == 1)
        func expect(_ value: UInt64, _ what: String) async throws {
            let memory = await f.service.revisions().revision
            let disk = try await f.store.load()?.revision
            #expect(memory == value, "\(what)")
            #expect(disk == value, "\(what)")
        }
        _ = try await f.service.apply(ConfigurationChange(expectedRevision: 1, operations: [.upsertGroup(RuleGroup(id: "g3"))]))
        try await expect(2, "a persisted operation")
        _ = try await f.service.apply(ConfigurationChange(expectedRevision: 2, operations: [.setActiveProfile("work")]))
        try await expect(2, "setActiveProfile through updateConfiguration is runtime state")
        _ = try await f.service.setActiveProfile(nil)
        try await expect(2, "setActiveProfile is runtime state")
        // A subscription refresh works on the latest revision whatever the caller last read.
        let refreshed = try await f.service.replaceGroupRules(
            groupID: "g", rules: [Rule(id: "listed", action: .deny, destination: Destination(.domain, "x.example"))])
        #expect(refreshed == 3)
        try await expect(3, "replaceGroupRules")
        // A prompt reply that stores a rule.
        guard case .pending(let prompt) = try await f.coordinator.evaluate(flow("asked"), principal: principal) else {
            Issue.record("expected a prompt")
            return
        }
        let reply = try await f.service.respond(
            PromptReply(token: prompt.token, action: .allow, rule: Rule(id: "", action: .allow, destination: Destination(.ip, "203.0.113.9"))),
            principal: principal)
        #expect(reply.revision == 4)
        try await expect(4, "a stored prompt rule")
        // Re-encryption rewrites the configuration: one more.
        _ = try await f.service.recrypt(RecryptRequest(expectedRevision: 4, newKeyIdentifier: "k2"))
        try await expect(5, "recrypt")
        // Settings count on their own.
        let settings = try await f.service.updateSettings(SettingsChange(expectedRevision: 0, data: Data("{}".utf8)))
        #expect(settings == 1, "re-encryption leaves a missing settings file missing, so this is its first save")
    }

    /// The statistics journal could not hold it, and a configuration saved before the limit must go on working.
    @Test("a new rule ID over the limit is refused on every way in, and a stored one can still be edited")
    func aNewRuleIDOverTheLimitIsRefused() async throws {
        let long = String(repeating: "x", count: PolicyValidator.maximumIDBytes + 1)
        let stored = Rule(id: "old" + long, action: .deny)
        let f = try await fixture(Configuration(policy: Policy(rules: [stored], groups: [RuleGroup(id: "g")])))
        let new = Rule(id: long, action: .deny)
        for operation in [ConfigurationOperation.upsertRule(new), .replaceConfiguration(Configuration(policy: Policy(rules: [new])))] {
            await #expect(throws: PolicyError.self) {
                try await f.service.apply(ConfigurationChange(expectedRevision: 1, operations: [operation]), as: administrator())
            }
        }
        await #expect(throws: PolicyError.self) { try await f.service.replaceGroupRules(groupID: "g", rules: [new]) }
        #expect(throws: PolicyError.self) { try ConfigurationEdits.adding(new, to: Configuration(policy: Policy(rules: []))) }
        let result = try await f.service.apply(
            ConfigurationChange(expectedRevision: 1, operations: [.setRuleEnabled(id: stored.id, enabled: false)]), as: administrator())
        #expect(result.revision == 2)
    }

    @Test("a rule switched off and on again is the rule it was")
    func aRuleSwitchedOffAndOnIsTheRuleItWas() async throws {
        let rule = Rule(id: "r", action: .deny, destination: Destination(.host, "ads.example.com"))
        let f = try await fixture(Configuration(policy: Policy(rules: [rule])))
        for (revision, enabled) in [(1, false), (2, true)] {
            try await f.service.apply(
                ConfigurationChange(expectedRevision: UInt64(revision), operations: [.setRuleEnabled(id: "r", enabled: enabled)]), as: administrator())
        }
        #expect(await f.service.currentPolicy().rules.map { $0 } == [rule])
    }

    /// Pins invariants.md X20: origin first, then administrator, then the settings revision.
    @Test("settings checks run in order")
    func settingsChecksRunInOrder() async throws {
        let f = try await fixture()
        let stale = SettingsChange(expectedRevision: 9, data: Data("{}".utf8))
        let fromTerminal = await error { _ = try await f.service.updateSettings(stale, as: self.administrator(.terminal)) }
        #expect(fromTerminal == .unauthorized, "the origin is checked before the revision")
        let fromStandard = await error { _ = try await f.service.updateSettings(stale, as: self.standard()) }
        #expect(fromStandard == .unauthorized, "a stale revision from a standard user answers unauthorized")
        let fromAdministrator = await error { _ = try await f.service.updateSettings(stale, as: self.administrator()) }
        #expect(fromAdministrator == .revisionConflict(current: 0))
        let tooLarge = SettingsChange(expectedRevision: 0, data: Data((#"{"a":""# + String(repeating: "x", count: 256 * 1024) + #""}"#).utf8))
        let large = await error { _ = try await f.service.updateSettings(tooLarge, as: self.administrator()) }
        guard case .invalidConfiguration = large else {
            Issue.record("\(String(describing: large))")
            return
        }
        let array = await error { _ = try await f.service.updateSettings(SettingsChange(expectedRevision: 0, data: Data("[]".utf8)), as: self.administrator()) }
        guard case .invalidConfiguration = array else {
            Issue.record("\(String(describing: array))")
            return
        }
        let badRange = Data(#"{"settings":{"monitor":{"additionalLocalRanges":["not-an-address"]}}}"#.utf8)
        let range = await error { _ = try await f.service.updateSettings(SettingsChange(expectedRevision: 0, data: badRange), as: self.administrator()) }
        guard case .invalidConfiguration = range else {
            Issue.record("\(String(describing: range))")
            return
        }
        let revision = await f.service.settings().revision
        #expect(revision == 0, "nothing refused was saved")
    }

    /// Pins invariants.md X21: concurrent changes are serialized; one wins, the other conflicts, and the file matches memory.
    @Test("concurrent changes one wins one conflicts")
    func concurrentChangesOneWinsOneConflicts() async throws {
        let f = try await fixture()
        let service = f.service
        async let first = { try? await service.apply(ConfigurationChange(expectedRevision: 1, operations: [.setOperationMode(.silentDeny)])) }()
        async let second = { try? await service.apply(ConfigurationChange(expectedRevision: 1, operations: [.setOperationMode(.silentAllow)])) }()
        let results = await [first, second]
        #expect(results.compactMap { $0 }.count == 1, "exactly one change is applied")
        let memory = await service.currentConfiguration()
        let disk = try await f.store.load()
        #expect(memory.revision == 2)
        #expect(disk?.revision == 2)
        #expect(disk?.configuration.policy.mode == memory.configuration.policy.mode)
        // A change that fails validation leaves revision, file and live policy untouched.
        let invalid = await error {
            _ = try await service.apply(ConfigurationChange(expectedRevision: 2, operations: [.deleteRule(id: "missing")]))
        }
        guard case .invalidConfiguration = invalid else {
            Issue.record("\(String(describing: invalid))")
            return
        }
        let after = try await f.store.load()
        #expect(after?.revision == 2)
    }

    /// One row of the authorization matrix: whether `setup`'s actor may make `operation`.
    struct AuthorizationCase: Sendable, CustomTestStringConvertible {
        let name: String
        let operation: ConfigurationOperation
        let setup: String
        let allowed: Bool
        var testDescription: String { "\(name) as \(setup)" }
    }

    /// Every operation kind against an administrator, a standard user, and a standard user with each setting. The columns of `allowed` are:
    /// administrator, standard, standard with global editing, standard with profile switching off.
    static let authorizationCases: [AuthorizationCase] = {
        let user: UInt32 = 501
        var own = Rule(id: "own", action: .allow, destination: Destination(.ip, "192.0.2.1"))
        own.userID = user
        var foreign = own
        foreign.id = "foreign"
        foreign.userID = user + 1
        var ownInGroup = own
        ownInGroup.id = "own-grouped"
        ownInGroup.groupID = "g"
        let global = Rule(id: "global-2", action: .allow, destination: Destination(.ip, "192.0.2.2"))
        let rows: [(String, ConfigurationOperation, [Bool])] = [
            ("own rule", .upsertRule(own), [true, true, true, true]), ("global rule", .upsertRule(global), [true, false, true, false]),
            ("other user's rule", .upsertRule(foreign), [true, false, false, false]),
            ("own rule in a group", .upsertRule(ownInGroup), [true, false, false, false]),
            ("delete global", .deleteRule(id: "global"), [true, false, true, false]),
            ("disable global", .setRuleEnabled(id: "global", enabled: false), [true, false, true, false]),
            ("group", .upsertGroup(RuleGroup(id: "g2")), [true, false, true, false]),
            ("list", .replaceNameList(group: RuleGroup(id: "l2", isBlocklist: true), names: ["l.example"]), [true, false, true, false]),
            ("delete group", .deleteGroup(id: "g", deleteRules: false), [true, false, true, false]),
            ("profile", .upsertProfile(Profile(id: "home", name: "Home")), [true, false, false, false]),
            ("delete profile", .deleteProfile(id: "work"), [true, false, false, false]),
            ("mode", .setOperationMode(.silentDeny), [true, false, false, false]),
            ("switch profile", .setActiveProfile("work"), [true, true, true, false]),
            (
                "replace", .replaceConfiguration(Configuration(policy: Policy(rules: []), profiles: [Profile(id: "work", name: "Work")])),
                [true, false, true, false]
            )
        ]
        return ["admin", "standard", "global", "noSwitching"].enumerated().flatMap { column, setup in
            rows.map { AuthorizationCase(name: $0.0, operation: $0.1, setup: setup, allowed: $0.2[column]) }
        }
    }()

    /// Pins invariants.md X23, F31, M31 and X24: every operation kind for an administrator, a standard user, and a standard user with each setting.
    @Test("an operation is allowed or refused by actor and setting", arguments: authorizationCases)
    func authorizationMatrixOfEveryOperation(row: AuthorizationCase) async throws {
        let f = try await fixture()
        switch row.setup {
        case "global": try await turnOn(f, #""allowGlobalRuleEditing":true"#)
        case "noSwitching": try await turnOn(f, #""allowProfileSwitching":false"#)
        default: break
        }
        let actor = row.setup == "admin" ? administrator() : standard()
        let result = await error { _ = try await f.service.apply(ConfigurationChange(expectedRevision: 1, operations: [row.operation]), as: actor) }
        let allowed = result != .unauthorized
        #expect(allowed == row.allowed, "\(row.name) as \(row.setup): \(String(describing: result))")
    }

    /// Pins invariants.md X23 and F31: settings, re-encryption, profile switching, subscriptions and code requirements.
    @Test("authorization of the other writes")
    func authorizationOfTheOtherWrites() async throws {
        let f = try await fixture()
        let settings = await error { _ = try await f.service.updateSettings(SettingsChange(expectedRevision: 0, data: Data("{}".utf8)), as: self.standard()) }
        #expect(settings == .unauthorized)
        let recrypt = await error { _ = try await f.service.recrypt(RecryptRequest(expectedRevision: 1, newKeyIdentifier: "k2"), as: self.standard()) }
        #expect(recrypt == .unauthorized)
        _ = try await f.service.setActiveProfile("work", as: standard())
        let subscriptions = await error { try await f.service.authorizeSubscriptionWrite(as: self.standard()) }
        #expect(subscriptions == .unauthorized)
        try await f.service.authorizeSubscriptionWrite(as: administrator())
        try await turnOn(f, #""allowGlobalRuleEditing":true,"allowProfileSwitching":false"#)
        try await f.service.authorizeSubscriptionWrite(as: standard())
        let switching = await error { _ = try await f.service.setActiveProfile(nil, as: self.standard()) }
        #expect(switching == .unauthorized)
        _ = try await f.service.setActiveProfile(nil, as: administrator())
        let stillAdminOnly = await error {
            _ = try await f.service.updateSettings(SettingsChange(expectedRevision: 1, data: Data("{}".utf8)), as: self.standard())
        }
        #expect(stillAdminOnly == .unauthorized, "global editing does not extend to settings")
    }

    /// Pins invariants.md X24 (owner decision 2): the service's own calls carry the explicit `.internal` authority, which passes every
    /// check of the table, the origin gate included, whatever the settings say.
    @Test("the internal authority passes every check")
    func theInternalAuthorityPassesEveryCheck() async throws {
        let f = try await fixture()
        let operations: [ConfigurationOperation] = [.setOperationMode(.silentDeny), .deleteProfile(id: "work")]
        _ = try await f.service.apply(ConfigurationChange(expectedRevision: 1, operations: operations), as: .internal)
        _ = try await f.service.updateSettings(SettingsChange(expectedRevision: 0, data: Data("{}".utf8)), as: .internal)
        try await f.service.authorizeSubscriptionWrite(as: .internal)
        try await f.service.authorizeSubscriptionWriteOrigin(as: .internal)
        for operation in AgentOperation.allCases { try await f.service.authorize(operation, as: .internal) }
        let revision = await f.service.revisions()
        #expect(revision == ConfigurationRevisions(revision: 2, settingsRevision: 1))
        #expect(ConfigurationActor.internal.standing == .internal)
        #expect(ConfigurationActor.internal.userID == nil)
    }

    /// Pins invariants.md X25: a `once` rule needs no writer right but comes from the app alone.
    @Test("once replies come from the app alone")
    func onceRepliesComeFromTheAppAlone() async throws {
        let f = try await fixture()
        var once = Rule(id: "", action: .allow, destination: Destination(.ip, "203.0.113.9"))
        once.lifetime = Lifetime(.once)
        guard case .pending(let prompt) = try await f.coordinator.evaluate(flow("p1"), principal: principal) else {
            Issue.record("prompt")
            return
        }
        // From a terminal: refused, even though nothing would be stored.
        let terminal = await error {
            _ = try await f.service.respond(
                PromptReply(token: prompt.token, action: .allow, rule: once), principal: self.principal, as: self.standard(.terminal))
        }
        #expect(terminal == .unauthorized)
        // A standard user without global editing may answer with a once rule for everyone: it stores nothing.
        let answered = try await f.service.respond(PromptReply(token: prompt.token, action: .allow, rule: once), principal: principal, as: standard())
        #expect(!answered.ruleStored)
        #expect(answered.decision.action == .allow)
        // The same rule with a lasting lifetime needs global editing.
        guard case .pending(let next) = try await f.coordinator.evaluate(flow("p2"), principal: principal) else {
            Issue.record("prompt")
            return
        }
        let lasting = await error {
            _ = try await f.service.respond(
                PromptReply(token: next.token, action: .allow, rule: Rule(id: "", action: .allow, destination: Destination(.ip, "203.0.113.9"))),
                principal: self.principal, as: self.standard())
        }
        #expect(lasting == .unauthorized)
    }

    /// Pins invariants.md X26: subscription and log-level writes from a terminal or a scripting host need their permission, administrators
    /// included.
    @Test("subscription and log-level writes check the origin")
    func subscriptionAndLogLevelWritesCheckTheOrigin() async throws {
        let f = try await fixture()
        for origin in [ClientOrigin.terminal, .guiScripting] {
            let subscription = await error { try await f.service.authorizeSubscriptionWrite(as: self.administrator(origin)) }
            #expect(subscription == .unauthorized, "\(origin)")
            let log = await error { try await f.service.authorizeSubscriptionWriteOrigin(as: self.administrator(origin)) }
            #expect(log == .unauthorized, "\(origin)")
        }
        try await turnOn(f, #""allowTerminalAccess":true"#)
        let withoutPermission = await error { try await f.service.authorizeSubscriptionWrite(as: self.administrator(.terminal)) }
        #expect(withoutPermission == .unauthorized, "the switch alone, as an earlier version saved it")
        try await turnOn(f, #""allowTerminalAccess":true,"programAccess":["changeRules","changeSettings"],"programAccessUntil":4000000000"#)
        try await f.service.authorizeSubscriptionWrite(as: administrator(.terminal))
        try await f.service.authorizeSubscriptionWriteOrigin(as: administrator(.terminal))
        let scripting = await error { try await f.service.authorizeSubscriptionWriteOrigin(as: self.administrator(.guiScripting)) }
        #expect(scripting == .unauthorized)
    }

    /// Pins invariants.md D18 and K35 (BUG-SVC-01): one invalid range in the saved settings must not reset the other enforced settings.
    @Test("an invalid saved range keeps the other settings")
    func anInvalidSavedRangeKeepsTheOtherSettings() async throws {
        let saved =
            #"{"schema":1,"settings":{"general":{"blockAllTraffic":true},"security":{"allowTerminalAccess":true},"#
            + #""monitor":{"additionalLocalRanges":["192.0.2.0/24","not-an-address"]}}}"#
        let f = try await fixture(savedSettings: saved)
        let shown = await f.service.settings()
        #expect(shown.data == Data(saved.utf8), "the app is shown what was saved")
        let controls = await f.coordinator.currentControls()
        let enforced = await f.service.enforcedSettings()
        #expect(controls.blockAllTraffic, "Block All Traffic is saved on, so it is enforced")
        #expect(enforced.allowTerminalAccess)
        #expect(enforced.additionalLocalRanges == ["192.0.2.0/24"], "only the bad range is dropped")
    }

    /// BUG-SVC-08: once the rule is saved, the reply says it is stored, even when the coordinator stops before it can apply it.
    @Test("a rule saved while the coordinator stops is reported as stored")
    func aRuleSavedWhileTheCoordinatorStopsIsReportedAsStored() async throws {
        let stopper = StopOnUserResponse()
        let f = try await fixture(observer: stopper)
        stopper.coordinator = f.coordinator
        guard case .pending(let prompt) = try await f.coordinator.evaluate(flow("asked"), principal: principal) else {
            Issue.record("expected a prompt")
            return
        }
        let rule = Rule(id: "saved", action: .allow, destination: Destination(.ip, "203.0.113.9"))
        let reply = try await f.service.respond(PromptReply(token: prompt.token, action: .allow, rule: rule), principal: principal)
        #expect(reply.decision.action == .allow)
        #expect(reply.ruleStored, "the rule is on disk and in memory")
        #expect(reply.revision == 2)
        #expect(reply.ruleError == "stopped", "the failure to apply it is reported on its own")
        let stored = try await f.store.load()
        #expect(stored?.revision == 2)
        #expect(stored?.configuration.policy.rules.contains { $0.id == "saved" } == true)
    }
}
