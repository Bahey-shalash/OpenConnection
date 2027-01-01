import Foundation
import PolicyCore
import PolicyWire

/// Owns the live configuration: the saved rules, groups, profiles and mode (through `EncryptedConfigurationStore`),
/// the opaque app settings (through `EncryptedSettingsStore`) and the active profile. Every change is validated
/// with `PolicyEngine`, saved, and only then given to the `PolicyCoordinator`. Changes are serialized; a caller's
/// `expectedRevision` must match, otherwise nothing happens (`ServiceError.revisionConflict`).
///
/// The service is the one writer and its lock (SRP-SVC-03). The jobs behind it are collaborators it calls with the lock held:
/// `RequestAuthorizer` (who may do what), `ConfigurationEdits` (what a change makes of the configuration), `EnforcedSettingsStore`
/// (the settings), `ActiveProfileTracker` (the active profile and network), `ApplicationChangeProtection` (the identity guard's
/// trust data) and `StoreRekeyer` (re-encryption).
public actor ConfigurationService: ActiveProfileProviding {
    private let store: EncryptedConfigurationStore
    private var keyIdentifier: String
    let coordinator: PolicyCoordinator
    private let traffic: TrafficStatsHub?
    let changes: ServiceChangeHub?
    /// Cross-checks provider reports when the filter-verification setting is on. Give it to the provider listener.
    public nonisolated let filterVerifier: FilterVerifier
    let enforced: EnforcedSettingsStore
    let profiles: ActiveProfileTracker
    private(set) var configuration: Configuration
    private var revision: UInt64
    private let repairs: StorageRepairs?
    private var sessionRules = LoginSessionRules()
    private var keyRotationHandler: (@Sendable (String) async throws -> Void)?
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// `loaded` is the configuration the coordinator was built from.
    /// - Parameter stateStore: encrypted file for the active profile and last network. When it holds a state, that state's
    ///   profile replaces `activeProfileID` (a restart keeps what the person or network discovery chose).
    /// - Parameter carefulStart: what the host left out or took back before it loaded anything, for `repairs`.
    public init(
        store: EncryptedConfigurationStore, settingsStore: EncryptedSettingsStore? = nil, keyIdentifier: String,
        loaded: StoredConfiguration, activeProfileID: String?, coordinator: PolicyCoordinator, traffic: TrafficStatsHub? = nil,
        stateStore: EncryptedSettingsStore? = nil, changes: ServiceChangeHub? = nil, filterVerifier: FilterVerifier? = nil,
        carefulStart: StorageRepairs = .none
    ) async throws {
        self.store = store
        self.keyIdentifier = keyIdentifier
        self.coordinator = coordinator
        self.traffic = traffic
        self.changes = changes
        self.filterVerifier = filterVerifier ?? FilterVerifier(changes: changes)
        configuration = loaded.configuration
        configuration.policy.filterEnabled = nil
        revision = loaded.revision
        let enforced = EnforcedSettingsStore(store: settingsStore)
        let profiles = ActiveProfileTracker(store: stateStore, activeProfileID: activeProfileID)
        try await enforced.load()
        enforced.measureProgramAccess(byTheApp: true, now: coordinator.currentTime, elapsed: coordinator.currentElapsed)
        self.enforced = enforced
        self.profiles = profiles
        repairs = carefulStart.adding(
            rules: loaded.repairs.previousVersion, settings: enforced.restored, emptiedLists: loaded.repairs.emptiedLists,
            pausedLists: loaded.repairs.pausedLists)
        self.filterVerifier.setEnabled(enforced.settings.filterVerification)
        traffic?.setRecording(enforced.settings.recordHistory)
        await coordinator.setControls(TrafficControls(enforced.settings))
        try await profiles.load(knownProfiles: loaded.configuration.profiles)
        sessionRules = LoginSessionRules(deleted: profiles.state.sessionRules ?? [:])
        // The coordinator was built before this service knew the saved profile, the Focus of the people or the extra ranges.
        if profiles.inputs.assignment != ProfileAssignment(mac: activeProfileID, everyoneElse: activeProfileID)
            || !enforced.settings.additionalLocalRanges.isEmpty
        {
            try await enforce(try project(configuration, profiles.activeProfileID))
        }
        await coordinator.setQuestionHolders(profiles.inputs.questionHolders)
        await coordinator.setActiveProfileProvider(self)
    }

    // MARK: serialization

    func acquire() async {
        if busy { await withCheckedContinuation { waiters.append($0) } } else { busy = true }
    }
    func release() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }

    // MARK: reads

    public func revisions() -> ConfigurationRevisions {
        ConfigurationRevisions(revision: revision, settingsRevision: enforced.revision, repairs: openRepairs)
    }
    /// `repairs` without the lists that hold rules again: those block as before, so there is nothing left to tell.
    private var openRepairs: StorageRepairs? {
        guard let repairs, !repairs.emptiedLists.isEmpty || repairs.pausedLists != nil else { return repairs }
        return repairs.leavingOut(Set(configuration.policy.rules.countsByGroup.keys))
    }
    /// The raw saved policy including every profile's rules. For schedulers; not what the engine evaluates.
    public func currentPolicy() -> Policy { configuration.policy }
    public func currentConfiguration() -> (configuration: Configuration, revision: UInt64) { (configuration, revision) }

    /// `userID` is the caller, whose Focus may ask for another profile than the Mac's. nil for the Mac. The same holds for the reads below.
    public func snapshot(includeBlocklistRules: Bool = true, for userID: UInt32? = nil) -> ConfigurationSnapshot {
        let (shown, omitted) = includeBlocklistRules ? (configuration, [:]) : ConfigurationEdits.withoutBlocklistRules(configuration)
        return ConfigurationSnapshot(
            revision: revision, settingsRevision: enforced.revision, configuration: shown, activeProfileID: activeProfileID(for: userID),
            effectiveMode: effectiveMode(for: userID), omittedRuleCounts: omitted, pausedLists: openRepairs?.pausedLists)
    }
    /// All rules, when they are still those of `revision`.
    func rules(at wanted: UInt64) throws -> RuleList {
        guard wanted == revision else { throw ServiceError.revisionConflict(current: revision) }
        return configuration.policy.rules
    }
    public func settings() -> SettingsSnapshot { enforced.snapshot }
    /// The enforced part of the settings, as parsed from the saved object and with the switches in force.
    public func enforcedSettings() -> ServiceSettings { enforced.inForce }
    /// What the DNS proxy reads at start and whenever `settingsRevision` or the active profile changed (`ProviderRPC.dnsProxySettings`). The app
    /// writes the profile of that moment into them; the one active now takes its place, because the proxy starts with it and keeps a copy.
    public func dnsProxySettings() -> Data? {
        guard let stored = enforced.settings.dnsProxy, var settings = (try? JSONSerialization.jsonObject(with: stored)) as? [String: Any],
            settings["activeProfile"] as? String != profiles.activeProfileID
        else { return enforced.settings.dnsProxy }
        settings["activeProfile"] = profiles.activeProfileID
        return (try? JSONSerialization.data(withJSONObject: settings, options: [.sortedKeys])) ?? stored
    }
    public func activeProfileState() -> ActiveProfileState { profiles.profileState(for: nil) }
    func activeProfileState(for userID: UInt32) -> ActiveProfileState { profiles.profileState(for: userID) }
    public func settingsRevision() -> UInt64? { enforced.revision }
    public func networkStatus() -> NetworkStatus { profiles.network }
    /// Revisions and active profile, for change notifications.
    public func summary(for userID: UInt32? = nil) -> (revisions: ConfigurationRevisions, activeProfileID: String?) {
        (revisions(), activeProfileID(for: userID))
    }
    /// What the filter keeps while the service is away (F-02): `closed` for Block Everything or Silent Deny, `ask` for the interactive mode,
    /// `open` for Silent Allow. As for every verdict, Block Everything wins over a protection that is switched off, and that over any mode.
    /// The filter has one answer for the whole Mac, so a person's own Focus does not count here.
    /// It goes by the switches in force: a pause that ends is over before the settings that say so are saved.
    public func filterProtection() async -> FilterProtection {
        let controls = await coordinator.currentControls()
        if controls.blockAllTraffic { return .closed }
        guard controls.filterEnabled else { return .open }
        switch effectiveMode(for: nil) {
        case .silentDeny: return .closed
        case .interactive: return .ask
        case .silentAllow: return .open
        }
    }
    /// What an explanation names beside the rules: the revision, profile and mode in force, and whether names are blocked at the lookup.
    func explainedState(for userID: UInt32) -> (revision: UInt64, activeProfileID: String?, mode: OperationMode, blocksNames: Bool) {
        (revision, activeProfileID(for: userID), effectiveMode(for: userID), enforced.inForce.blocksNames)
    }
    private func activeProfileID(for userID: UInt32?) -> String? { profiles.inputs.assignment.profile(for: userID) }
    private func effectiveMode(for userID: UInt32?) -> OperationMode {
        ConfigurationProjection.effectiveMode(configuration: configuration, activeProfileID: activeProfileID(for: userID))
    }

    // MARK: authorization

    /// The authorization table answered against the settings in force now (`RequestAuthorizer`).
    var authorizer: RequestAuthorizer { RequestAuthorizer(settings: enforced.inForce(at: coordinator.currentElapsed), now: coordinator.currentTime) }
    /// What the endpoint asks before every call, whichever part of the service answers it.
    func authorizeOrigin(of operation: AgentOperation, as actor: ConfigurationActor) throws { try authorizer.authorizeOrigin(of: operation, as: actor) }
    /// For the endpoint's own operations (log levels, other users' rows); the service's methods check their own.
    public func authorize(_ operation: AgentOperation, as actor: ConfigurationActor) throws { try authorizer.authorize(operation, as: actor) }
    public func mayShowOtherUsers(as actor: ConfigurationActor) -> Bool { authorizer.mayShowOtherUsers(actor) }
    /// Subscriptions are global rule groups: a writer or "Allow Global Rule Editing", and the origin gate.
    public func authorizeSubscriptionWrite(as actor: ConfigurationActor) throws { try authorize(.addSubscription, as: actor) }
    func authorizeSubscription(_ kind: SubscriptionKindWire, as actor: ConfigurationActor) throws { try authorizer.authorizeSubscription(kind, as: actor) }
    /// Log-level calls: a writer and the origin gate.
    public func authorizeSubscriptionWriteOrigin(as actor: ConfigurationActor) throws { try authorize(.setLogCategory, as: actor) }

    // MARK: configuration changes

    @discardableResult
    public func apply(_ change: ConfigurationChange, as actor: ConfigurationActor) async throws -> ConfigurationChangeResult {
        await acquire()
        defer { release() }
        guard change.expectedRevision == revision else { throw ServiceError.revisionConflict(current: revision) }
        guard !change.operations.isEmpty, change.operations.count <= ConfigurationWire.maximumOperations else {
            throw ServiceError.invalidConfiguration("1 to \(ConfigurationWire.maximumOperations) operations required")
        }
        let saved = configuration.policy.rules
        try authorizer.authorize(change.operations, existing: { id in saved.rule(id) }, as: actor)
        let edit = try await edited(by: change.operations)
        var inputs = profiles.inputs
        if case .setActiveProfile(let chosen)? = change.operations.last(where: { if case .setActiveProfile = $0 { true } else { false } }) {
            inputs.choose(chosen)
        }
        inputs.keep(only: edit.configuration.profiles)
        let active = inputs.forTheMac.profileID
        try authorizer.authorizeEffect(from: (configuration, profiles.inputs), to: (edit.configuration, inputs), as: actor)
        let projected = try project(edit.configuration, active)
        let removed = ConfigurationEdits.removedRuleIDs(from: configuration, to: edit.configuration)
        var newRevision = revision
        if edit.persist { newRevision = try await save(projected) }
        // The saved state is authoritative; keep memory in step before the coordinator can fail (stopped).
        let profileChanged = inputs != profiles.inputs
        // The one with its long lists packed, which the engine shares.
        configuration = projected.configuration
        revision = newRevision
        if profileChanged { await profiles.record(inputs, source: .manual, at: coordinator.currentTime) }
        await profiles.record(sessionRules: sessionRules.deleted(from: configuration.policy.rules))
        try await enforce(projected)
        if !removed.isEmpty { traffic?.forgetRules(removed) }
        var kinds = Set<ChangeKind>()
        if edit.persist { kinds.insert(.configuration) }
        if profileChanged { kinds.insert(.activeProfile) }
        changes?.publish(kinds)
        Log.notice(.config, "Configuration changed (revision \(revision), \(change.operations.count) operation(s))")
        return ConfigurationChangeResult(
            revision: revision, activeProfileID: activeProfileID(for: actor.userID), effectiveMode: effectiveMode(for: actor.userID),
            removedRuleIDs: Array(removed.prefix(ConfigurationChangeResult.maximumRemovedIDs)))
    }

    /// What `operations` make of the configuration, with the paused lists left whole and the login sessions of before a restart left ended.
    private func edited(by operations: [ConfigurationOperation]) async throws -> (configuration: Configuration, persist: Bool) {
        var edit = try ConfigurationEdits.applying(operations, to: configuration, active: profiles.activeProfileID)
        sessionRules.endOthers(in: &edit.configuration.policy.rules, after: operations, on: configuration.policy.rules)
        if let paused = openRepairs?.pausedLists {
            try ConfigurationEdits.checkPausedLists(paused, stayWholeAfter: operations, in: edit.configuration)
            edit.configuration.policy.rules.switchOff(await switchedOffIDs(inListsReplacedBy: operations))
        }
        return (edit.configuration, edit.persist)
    }

    /// Replaces the rules of one group, for subscription updates. Unlike `apply` it works on whatever the latest
    /// revision is: the subscription's content is authoritative for its group, and nothing else is touched. An
    /// existing group keeps its own flags; a missing one is created from `creating`. A rule that is switched off
    /// stays off when the same rule ID comes back, unless `base`, the group as the new rules were worked out from it,
    /// shows that its switch has not changed since (see `ConfigurationEdits.replacingGroupRules`).
    @discardableResult
    public func replaceGroupRules(
        groupID: String, rules: some Sequence<Rule> & Sendable, creating group: RuleGroup? = nil, since base: RuleList? = nil
    ) async throws -> UInt64 {
        await acquire()
        defer { release() }
        return try await setGroupRules(groupID: groupID, rules: rules, creating: group, since: base)
    }
    /// Creates a group that is not there yet, without rules. One that is there keeps its rules and flags.
    public func createGroupIfMissing(_ group: RuleGroup) async throws {
        await acquire()
        defer { release() }
        guard !(configuration.policy.groups ?? []).contains(where: { $0.id == group.id }) else { return }
        _ = try await setGroupRules(groupID: group.id, rules: [], creating: group)
    }
    /// The change itself. The caller holds the turn (`acquire`).
    private func setGroupRules(
        groupID: String, rules: some Sequence<Rule> & Sendable, creating group: RuleGroup?, since base: RuleList? = nil
    ) async throws -> UInt64 {
        var candidate = try ConfigurationEdits.replacingGroupRules(of: groupID, with: rules, creating: group, since: base, in: configuration)
        candidate.policy.rules.switchOff(await switchedOffIDs(inPausedList: groupID))
        return try await replaceRules(with: candidate)
    }
    private func switchedOffIDs(inListsReplacedBy operations: [ConfigurationOperation]) async -> Set<String> {
        var ids: Set<String> = []
        for case .replaceNameList(let group, _) in operations { ids.formUnion(await switchedOffIDs(inPausedList: group.id)) }
        return ids
    }
    /// What the person had switched off in a list that was left out of memory: it has no entries here that could say so.
    private func switchedOffIDs(inPausedList groupID: String) async -> Set<String> {
        guard openRepairs?.pausedLists?.contains(groupID) == true else { return [] }
        do { return try await store.switchedOffIDs(inPausedList: groupID) } catch {
            Log.error(.config, "Entries that were switched off in a blocklist are on again, because its last version could not be read", detail: groupID)
            return []
        }
    }
    /// Saves a configuration whose rules changed and puts it in force. The caller holds the turn (`acquire`).
    private func replaceRules(with candidate: Configuration) async throws -> UInt64 {
        let projected = try project(candidate, profiles.activeProfileID)
        let newRevision = try await save(projected)
        configuration = projected.configuration
        revision = newRevision
        try await enforce(projected)
        changes?.publish(.configuration)
        return newRevision
    }

    /// Stores the rule a program suggests, switched off, for the caller's own user. A suggestion that waits already is not stored twice, and
    /// only so many may wait.
    public func propose(_ proposal: RuleProposal, as actor: ConfigurationActor) async throws -> RuleProposalResult {
        await acquire()
        defer { release() }
        try authorizer.authorize(.proposeRule, as: actor)
        guard let userID = actor.userID else { throw ServiceReplyError.unauthorized }
        let rule = try RuleProposals.rule(for: proposal, userID: userID)
        let waiting = configuration.policy.rules.individual.filter { $0.isWaitingProposal && $0.userID == userID }
        if let known = try RuleProposals.waiting(like: rule, in: waiting) { return RuleProposalResult(ruleID: known.id, revision: revision) }
        guard waiting.count < RuleProposals.maximumWaiting else {
            throw ServiceError.invalidConfiguration("\(RuleProposals.maximumWaiting) suggested rules are waiting for the owner")
        }
        let newRevision = try await replaceRules(with: try ConfigurationEdits.adding(rule, to: configuration))
        Log.notice(.config, "A program suggested a rule (revision \(newRevision))")
        return RuleProposalResult(ruleID: rule.id, revision: newRevision)
    }

    /// Deletes the rules whose lifetime is over (`ConfigurationEdits.endedRuleIDs`). The host calls it before it accepts connections and
    /// then now and again; nothing depends on the app being open. The engine already ignores an ended rule, so this keeps the list clean,
    /// except after a restart, when it is what ends the "until logout" rules. If the file cannot be written the rules are gone from memory
    /// all the same, and the next start deletes them again. Returns their IDs.
    @discardableResult
    public func removeEndedRules(bootID: String, liveness: any ProcessLivenessChecking) async -> [String] {
        await acquire()
        defer { release() }
        let sameBoot = profiles.hasCleanedUp(in: bootID)
        if !sameBoot {
            sessionRules = LoginSessionRules()
            profiles.forgetSessionRules()
        }
        let ended = ConfigurationEdits.endedRuleIDs(in: configuration.policy, at: coordinator.currentTime, bootID: bootID, sameBoot: sameBoot) {
            liveness.isAlive(instanceID: $0) == false
        }
        guard !ended.isEmpty else {
            await profiles.recordCleanup(in: bootID, revision: revision)
            return []
        }
        var candidate = configuration
        candidate.policy.rules.removeRules(withIDs: ended)
        let projected: ProjectedConfiguration
        do {
            projected = try project(candidate, profiles.activeProfileID)
            try await enforce(projected)
        } catch {
            Log.error(.config, "Ended rules could not be removed", detail: "\(error)")
            return []
        }
        configuration = projected.configuration
        profiles.beginCleanup(in: bootID, revision: revision)
        do { revision = try await save(projected) } catch { Log.error(.config, "Ended rules are removed but could not be saved", detail: "\(error)") }
        await profiles.recordCleanup(in: bootID, revision: revision)
        let removed = ended.sorted()
        traffic?.forgetRules(removed)
        changes?.publish(.configuration)
        Log.notice(.config, "Removed \(removed.count) rule(s) whose time was over (revision \(revision))")
        return removed
    }

    // MARK: settings

    @discardableResult
    public func updateSettings(_ change: SettingsChange, as actor: ConfigurationActor) async throws -> UInt64 {
        await acquire()
        defer { release() }
        guard enforced.store != nil else { throw ServiceReplyError.unavailable }
        let proposed = ServiceSettings(json: change.data)
        try authorizer.authorizeSettings(proposed, as: actor)
        let inForce = (configuration, profiles.inputs)
        try authorizer.authorizeEffect(from: inForce, to: inForce, proposed: proposed, as: actor)
        let previous = try await enforced.save(change)
        enforced.measureProgramAccess(byTheApp: actor.origin == .direct, now: coordinator.currentTime, elapsed: coordinator.currentElapsed)
        let parsed = enforced.settings
        filterVerifier.setEnabled(parsed.filterVerification)
        traffic?.setRecording(parsed.recordHistory)
        // Block-everything and Apple-programs apply to waiting prompts and to every flow admitted from now on, before anything else is announced.
        await coordinator.setControls(TrafficControls(parsed))
        if parsed.filterFailMode != previous.filterFailMode || parsed.filterDamagedStateDefault != previous.filterDamagedStateDefault {
            await coordinator.callFilter()
        }
        changes?.publish(.settings)
        // Enforced settings that change what the engine evaluates or what discovery does take effect now.
        if parsed.additionalLocalRanges != previous.additionalLocalRanges {
            try await enforce(try project(configuration, profiles.activeProfileID))
            // Said again: whoever looked at the first word may have seen the rules from before.
            changes?.publish(.settings)
        }
        let switchingChanged =
            parsed.automaticProfileSwitching
            && (!previous.automaticProfileSwitching || parsed.unknownNetwork != previous.unknownNetwork
                || parsed.unknownNetworkProfileID != previous.unknownNetworkProfileID)
        if switchingChanged, let last = profiles.state.network?.snapshot {
            // The settings are saved and in force, so this is not their failure. The next network change tries again.
            do { _ = try await evaluateNetwork(last, isNew: true) } catch {
                Log.error(.config, "The profile for this network could not be applied after a settings change", detail: "\(error)")
            }
        }
        return enforced.revision
    }

    // MARK: prompt replies

    /// Answers a prompt, optionally storing the rule that came with the answer. The user's answer for this flow is
    /// final even when the rule cannot be saved (`ruleError`). An invalid rule rejects the whole reply and the
    /// prompt stays pending, so the person can correct it.
    public func respond(
        _ reply: PromptReply, principal: AgentPrincipal, as actor: ConfigurationActor, closingPlacesOf role: IdentityRole? = nil
    ) async throws -> PromptReplyResult {
        guard reply.action != .ask else { throw ServiceError.invalidResponse }
        guard let offered = reply.rule else {
            // A bare answer is the prompt owner's (the coordinator checks the owner).
            try authorizer.authorizeReply(rule: nil, as: actor)
            let decision = try await coordinator.respond(
                token: reply.token, action: reply.action, principal: principal, administrator: actor.isAdministrator)
            return PromptReplyResult(decision: decision, ruleStored: false, ruleID: nil, revision: nil, ruleError: nil)
        }
        await acquire()
        defer { release() }
        try authorizer.authorizeReply(rule: offered, as: actor)
        let prompt = try await coordinator.pendingPrompt(token: reply.token, principal: principal, administrator: actor.isAdministrator)
        let (rule, storeIt) = try ConfigurationEdits.replyRule(offered, for: prompt, action: reply.action)
        let rules = ConfigurationEdits.rules(for: rule, answering: prompt.flow)
        var candidate = try storeIt ? rules.reduce(configuration) { try ConfigurationEdits.adding($1, to: $0) } : configuration
        let outlived = storeIt ? await outlivedAllows(answered: prompt.flow, with: rules[0], as: actor) : []
        candidate.policy.rules.removeRules(withIDs: outlived)
        if storeIt, let role { closePlaces(of: role, in: prompt.flow, as: actor, in: &candidate) }
        let projected = try project(candidate, profiles.activeProfileID)
        // Taken while the flow's guard state exists: the provider retires it soon after the answer.
        let requirements = storeIt && reply.rememberIdentity != false ? await requirements(of: prompt.flow, under: candidate) : nil
        let decision = try await coordinator.respond(
            token: reply.token, action: reply.action, principal: principal, administrator: actor.isAdministrator, ruleID: storeIt ? rule.id : nil)
        guard storeIt else { return PromptReplyResult(decision: decision, ruleStored: false, ruleID: nil, revision: nil, ruleError: nil) }
        let newRevision: UInt64
        do { newRevision = try await save(projected) } catch {
            return PromptReplyResult(decision: decision, ruleStored: false, ruleID: rule.id, revision: nil, ruleError: ServiceReplyError.wire(for: error))
        }
        configuration = projected.configuration
        revision = newRevision
        let remembered = await remember(requirements)
        if !outlived.isEmpty { traffic?.forgetRules(outlived.sorted()) }
        // The rule is saved from here on, so the reply says so even when the coordinator cannot apply it (BUG-SVC-08).
        var applyError: String?
        do { try await enforce(projected) } catch { applyError = ServiceReplyError.wire(for: error) }
        changes?.publish(.configuration)
        return PromptReplyResult(
            decision: decision, ruleStored: true, ruleID: rule.id, revision: newRevision, ruleError: applyError, codeRequirementsStored: remembered)
    }

    // MARK: re-encryption

    /// The key identifier the stores are encrypted under now (the host saves it so a restart opens them).
    public func currentKeyIdentifier() -> String { keyIdentifier }
    /// Called after a successful `recrypt` with the new identifier, before it returns. If it throws, everything is rolled
    /// back under the old key, so the host's own record of the key identifier and the files on disk never disagree.
    public func setKeyRotationHandler(_ handler: (@Sendable (String) async throws -> Void)?) { keyRotationHandler = handler }

    /// Re-encrypts the configuration, settings, service state and code-requirement stores under `newKeyIdentifier`, which the
    /// host's key provider must already know (nothing is created here). Administrator only, and `expectedRevision` must be the
    /// current configuration revision. Each file is replaced atomically; the old key stays usable until its file is written. If a
    /// later store fails, the ones already rewritten are rewritten back under the old key (`StoreRekeyer`).
    public func recrypt(_ request: RecryptRequest, as actor: ConfigurationActor) async throws -> RecryptResult {
        await acquire()
        defer { release() }
        try authorizer.authorize(.recryptConfiguration, as: actor)
        guard request.expectedRevision == revision else { throw ServiceError.revisionConflict(current: revision) }
        let new = request.newKeyIdentifier
        let old = keyIdentifier
        try StoreRekeyer.validate(new, replacing: old)
        let rekeyer = StoreRekeyer(
            configurationStore: store, settingsStore: enforced.store, stateStore: profiles.store, codeRequirements: coordinator.identityGuard?.store)
        var revisions = StoreRekeyer.Revisions(configuration: revision, settings: enforced.revision, state: profiles.revision)
        let rewritten: [String]
        do { rewritten = try await rekeyer.rekey(configuration, from: old, to: new, revisions: &revisions, handler: keyRotationHandler) } catch {
            follow(revisions)
            throw error
        }
        follow(revisions)
        keyIdentifier = new
        await rekeyer.adopt(new)
        Log.notice(.config, "Configuration re-encrypted under a new key", detail: "\(old) -> \(new)")
        changes?.publish([.configuration, .settings])
        return RecryptResult(
            keyIdentifier: new, previousKeyIdentifier: old, revision: revisions.configuration, settingsRevision: revisions.settings, rewritten: rewritten)
    }

    /// Memory follows the files after a re-encryption, whether it succeeded or was rolled back.
    private func follow(_ revisions: StoreRekeyer.Revisions) {
        revision = revisions.configuration
        enforced.adopt(revision: revisions.settings)
        profiles.adopt(revision: revisions.state)
    }

    // MARK: internals

    private func save(_ projected: ProjectedConfiguration) async throws -> UInt64 {
        do {
            return try await store.save(projected.saved, keyIdentifier: keyIdentifier, expectedRevision: revision)
        } catch let error as ConfigurationStoreError {
            if case .revisionConflict(_, let actual) = error { throw ServiceError.revisionConflict(current: actual ?? 0) }
            throw ServiceError.storageFailure
        } catch { throw ServiceError.storageFailure }
    }

    /// Gives the coordinator the rules of a change, and how to work out those of the people whose Focus asks for another profile.
    func enforce(_ projected: ProjectedConfiguration) async throws {
        let assignment = profiles.inputs.assignment
        let personal = PersonalPolicies(assignment: assignment) { [ranges = enforced.settings.additionalLocalRanges, options = coordinator.engineOptions] in
            try ConfigurationProjection.project(
                projected.configuration, activeProfileID: $0, additionalLocalNetworkAddresses: ranges, options: options
            ).effective
        }
        try await coordinator.replacePolicy(projected.effective, pending: .reevaluate, personal: assignment.isUniform ? nil : personal)
    }
    func project(_ candidate: Configuration, _ active: String?) throws -> ProjectedConfiguration {
        do {
            return try ConfigurationProjection.project(
                candidate, activeProfileID: active, additionalLocalNetworkAddresses: enforced.settings.additionalLocalRanges,
                options: coordinator.engineOptions)
        } catch let error as PolicyError { throw ServiceError.invalidConfiguration(error.description) }
    }
}
