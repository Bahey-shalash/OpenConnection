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
    private let coordinator: PolicyCoordinator
    private let traffic: TrafficStatsHub?
    private let changes: ServiceChangeHub?
    /// Cross-checks provider reports when the filter-verification setting is on. Give it to the provider listener.
    public nonisolated let filterVerifier: FilterVerifier
    private let enforced: EnforcedSettingsStore
    private let profiles: ActiveProfileTracker
    private var configuration: Configuration
    private var revision: UInt64
    private let repairs: StorageRepairs?
    private var keyRotationHandler: (@Sendable (String) async throws -> Void)?
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// `loaded` is the configuration the coordinator was built from.
    /// - Parameter stateStore: encrypted file for the active profile and last network. When it holds a state, that state's
    ///   profile replaces `activeProfileID` (a restart keeps what the person or network discovery chose).
    public init(
        store: EncryptedConfigurationStore, settingsStore: EncryptedSettingsStore? = nil, keyIdentifier: String,
        loaded: StoredConfiguration, activeProfileID: String?, coordinator: PolicyCoordinator, traffic: TrafficStatsHub? = nil,
        stateStore: EncryptedSettingsStore? = nil, changes: ServiceChangeHub? = nil, filterVerifier: FilterVerifier? = nil
    ) async throws {
        self.store = store
        self.keyIdentifier = keyIdentifier
        self.coordinator = coordinator
        self.traffic = traffic
        self.changes = changes
        self.filterVerifier = filterVerifier ?? FilterVerifier(changes: changes)
        configuration = loaded.configuration
        revision = loaded.revision
        let enforced = EnforcedSettingsStore(store: settingsStore)
        let profiles = ActiveProfileTracker(store: stateStore, activeProfileID: activeProfileID)
        try await enforced.load()
        self.enforced = enforced
        self.profiles = profiles
        let found = StorageRepairs(rules: loaded.repairs.previousVersion, settings: enforced.restored, emptiedLists: loaded.repairs.emptiedLists)
        repairs = found == StorageRepairs(rules: false, settings: false, emptiedLists: []) ? nil : found
        self.filterVerifier.setEnabled(enforced.settings.filterVerification)
        traffic?.setRecording(enforced.settings.recordHistory)
        await coordinator.setControls(TrafficControls(enforced.settings))
        try await profiles.load(knownProfiles: loaded.configuration.profiles)
        // The coordinator was built before this service knew the saved profile or the extra ranges.
        if profiles.activeProfileID != activeProfileID || !enforced.settings.additionalLocalRanges.isEmpty {
            try await coordinator.replacePolicy(try project(configuration, profiles.activeProfileID).effective, pending: .reevaluate)
        }
        await coordinator.setActiveProfileProvider(self)
    }

    // MARK: serialization

    private func acquire() async {
        if busy { await withCheckedContinuation { waiters.append($0) } } else { busy = true }
    }
    private func release() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }

    // MARK: reads

    public func revisions() -> ConfigurationRevisions {
        ConfigurationRevisions(revision: revision, settingsRevision: enforced.revision, repairs: openRepairs)
    }
    /// `repairs` without the lists that hold rules again: those block as before, so there is nothing left to tell.
    private var openRepairs: StorageRepairs? {
        guard var open = repairs, !open.emptiedLists.isEmpty else { return repairs }
        let filled = Set(configuration.policy.rules.lazy.compactMap(\.groupID))
        open.emptiedLists.removeAll(where: filled.contains)
        return open == StorageRepairs(rules: false, settings: false, emptiedLists: []) ? nil : open
    }
    /// The raw saved policy including every profile's rules. For schedulers; not what the engine evaluates.
    public func currentPolicy() -> Policy { configuration.policy }
    public func currentConfiguration() -> (configuration: Configuration, revision: UInt64) { (configuration, revision) }

    public func snapshot(includeBlocklistRules: Bool = true) -> ConfigurationSnapshot {
        let (shown, omitted) = includeBlocklistRules ? (configuration, [:]) : ConfigurationEdits.withoutBlocklistRules(configuration)
        return ConfigurationSnapshot(
            revision: revision, settingsRevision: enforced.revision, configuration: shown, activeProfileID: profiles.activeProfileID,
            effectiveMode: effectiveMode, omittedRuleCounts: omitted)
    }
    public func settings() -> SettingsSnapshot { enforced.snapshot }
    /// The enforced part of the settings, as parsed from the saved object.
    public func enforcedSettings() -> ServiceSettings { enforced.settings }
    /// What the DNS proxy reads at start and whenever `settingsRevision` or the active profile changed (`ProviderRPC.dnsProxySettings`). The app
    /// writes the profile of that moment into them; the one active now takes its place, because the proxy starts with it and keeps a copy.
    public func dnsProxySettings() -> Data? {
        guard let stored = enforced.settings.dnsProxy, var settings = (try? JSONSerialization.jsonObject(with: stored)) as? [String: Any],
            settings["activeProfile"] as? String != profiles.activeProfileID
        else { return enforced.settings.dnsProxy }
        settings["activeProfile"] = profiles.activeProfileID
        return (try? JSONSerialization.data(withJSONObject: settings, options: [.sortedKeys])) ?? stored
    }
    public func activeProfileState() -> ActiveProfileState { profiles.profileState }
    public func settingsRevision() -> UInt64? { enforced.revision }
    public func networkStatus() -> NetworkStatus { profiles.network }
    /// Revisions and active profile, for change notifications.
    public func summary() -> (revisions: ConfigurationRevisions, activeProfileID: String?) { (revisions(), profiles.activeProfileID) }
    /// What an explanation names beside the rules: the revision, profile and mode in force, and whether names are blocked at the lookup.
    func explainedState() -> (revision: UInt64, activeProfileID: String?, mode: OperationMode, blocksNames: Bool) {
        (revision, profiles.activeProfileID, effectiveMode, enforced.settings.blocksNames)
    }
    /// What the filter keeps while the service is away (F-02): `closed` for Block Everything or Silent Deny, `ask` for the interactive mode,
    /// `open` for Silent Allow. As for every verdict, Block Everything wins over a protection that is switched off, and that over any mode.
    public func filterProtection() -> FilterProtection {
        if enforced.settings.blockAllTraffic { return .closed }
        guard enforced.settings.filterEnabled else { return .open }
        switch effectiveMode {
        case .silentDeny: return .closed
        case .interactive: return .ask
        case .silentAllow: return .open
        }
    }
    private var effectiveMode: OperationMode {
        ConfigurationProjection.effectiveMode(configuration: configuration, activeProfileID: profiles.activeProfileID)
    }

    // MARK: authorization

    /// The authorization table answered against the settings in force now (`RequestAuthorizer`).
    var authorizer: RequestAuthorizer { RequestAuthorizer(settings: enforced.settings, now: coordinator.currentTime) }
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
        try authorizer.authorize(change.operations, existing: { id in saved.first { $0.id == id } }, as: actor)
        let edit = try ConfigurationEdits.applying(change.operations, to: configuration, active: profiles.activeProfileID)
        try authorizer.authorizeEffect(from: (configuration, profiles.activeProfileID), to: (edit.configuration, edit.active), as: actor)
        let projected = try project(edit.configuration, edit.active)
        let removed = ConfigurationEdits.removedRuleIDs(from: configuration, to: edit.configuration)
        var newRevision = revision
        if edit.persist { newRevision = try await save(projected) }
        // The saved state is authoritative; keep memory in step before the coordinator can fail (stopped).
        let profileChanged = edit.active != profiles.activeProfileID
        configuration = edit.configuration
        revision = newRevision
        if profileChanged { await profiles.record(edit.active, source: .manual, at: coordinator.currentTime) }
        try await coordinator.replacePolicy(projected.effective, pending: .reevaluate)
        if !removed.isEmpty { traffic?.forgetRules(Array(removed.prefix(200))) }
        var kinds = Set<ChangeKind>()
        if edit.persist { kinds.insert(.configuration) }
        if profileChanged { kinds.insert(.activeProfile) }
        changes?.publish(kinds)
        Log.notice(.config, "Configuration changed (revision \(revision), \(change.operations.count) operation(s))")
        return ConfigurationChangeResult(revision: revision, activeProfileID: profiles.activeProfileID, effectiveMode: effectiveMode, removedRuleIDs: removed)
    }

    /// Replaces the rules of one group, for subscription updates. Unlike `apply` it works on whatever the latest
    /// revision is: the subscription's content is authoritative for its group, and nothing else is touched. An
    /// existing group keeps its own flags; a missing one is created from `creating`. A rule the user disabled
    /// stays disabled when the same rule ID comes back.
    @discardableResult
    public func replaceGroupRules(groupID: String, rules: [Rule], creating group: RuleGroup? = nil) async throws -> UInt64 {
        await acquire()
        defer { release() }
        return try await setGroupRules(groupID: groupID, rules: rules, creating: group)
    }
    /// Creates a group that is not there yet, without rules. One that is there keeps its rules and flags.
    public func createGroupIfMissing(_ group: RuleGroup) async throws {
        await acquire()
        defer { release() }
        guard !(configuration.policy.groups ?? []).contains(where: { $0.id == group.id }) else { return }
        _ = try await setGroupRules(groupID: group.id, rules: [], creating: group)
    }
    /// The change itself. The caller holds the turn (`acquire`).
    private func setGroupRules(groupID: String, rules: [Rule], creating group: RuleGroup?) async throws -> UInt64 {
        try await replaceRules(with: try ConfigurationEdits.replacingGroupRules(of: groupID, with: rules, creating: group, in: configuration))
    }
    /// Saves a configuration whose rules changed and puts it in force. The caller holds the turn (`acquire`).
    private func replaceRules(with candidate: Configuration) async throws -> UInt64 {
        let projected = try project(candidate, profiles.activeProfileID)
        let newRevision = try await save(projected)
        configuration = candidate
        revision = newRevision
        try await coordinator.replacePolicy(projected.effective, pending: .reevaluate)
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
        let waiting = configuration.policy.rules.filter { $0.isWaitingProposal && $0.userID == userID }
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
        let ended = ConfigurationEdits.endedRuleIDs(in: configuration.policy, at: coordinator.currentTime, bootID: bootID, sameBoot: sameBoot) {
            liveness.isAlive(instanceID: $0) == false
        }
        guard !ended.isEmpty else {
            await profiles.recordCleanup(in: bootID, revision: revision)
            return []
        }
        var candidate = configuration
        candidate.policy.rules.removeAll { ended.contains($0.id) }
        let projected: ProjectedConfiguration
        do {
            projected = try project(candidate, profiles.activeProfileID)
            try await coordinator.replacePolicy(projected.effective, pending: .reevaluate)
        } catch {
            Log.error(.config, "Ended rules could not be removed", detail: "\(error)")
            return []
        }
        configuration = candidate
        profiles.beginCleanup(in: bootID, revision: revision)
        do { revision = try await save(projected) } catch { Log.error(.config, "Ended rules are removed but could not be saved", detail: "\(error)") }
        await profiles.recordCleanup(in: bootID, revision: revision)
        let removed = ended.sorted()
        traffic?.forgetRules(Array(removed.prefix(200)))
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
        let inForce = (configuration, profiles.activeProfileID)
        try authorizer.authorizeEffect(from: inForce, to: inForce, proposed: proposed, as: actor)
        let previous = try await enforced.save(change)
        let parsed = enforced.settings
        filterVerifier.setEnabled(parsed.filterVerification)
        traffic?.setRecording(parsed.recordHistory)
        // Block-everything and Apple-programs apply to waiting prompts and to every flow admitted from now on, before anything else is announced.
        await coordinator.setControls(TrafficControls(parsed))
        changes?.publish(.settings)
        // Enforced settings that change what the engine evaluates or what discovery does take effect now.
        if parsed.additionalLocalRanges != previous.additionalLocalRanges {
            try await coordinator.replacePolicy(try project(configuration, profiles.activeProfileID).effective, pending: .reevaluate)
        }
        let switchingChanged =
            parsed.automaticProfileSwitching
            && (!previous.automaticProfileSwitching || parsed.unknownNetwork != previous.unknownNetwork
                || parsed.unknownNetworkProfileID != previous.unknownNetworkProfileID)
        if switchingChanged, let last = profiles.state.network?.snapshot {
            // The settings are saved and in force, so this is not their failure. The next network change tries again.
            do { _ = try await evaluateNetwork(last) } catch {
                Log.error(.config, "The profile for this network could not be applied after a settings change", detail: "\(error)")
            }
        }
        return enforced.revision
    }

    // MARK: active profile and network

    /// Switches the active profile and keeps it across restarts. nil clears it. A person's choice: the next network
    /// change may switch again when automatic switching is on.
    @discardableResult
    public func setActiveProfile(_ id: String?, as actor: ConfigurationActor) async throws -> ActiveProfileState {
        await acquire()
        defer { release() }
        try authorizer.authorize(.setActiveProfile, as: actor)
        if let id, !configuration.profiles.contains(where: { $0.id == id }) { throw ServiceError.invalidConfiguration("Unknown profile") }
        try authorizer.authorizeEffect(from: (configuration, profiles.activeProfileID), to: (configuration, id), as: actor)
        if id != profiles.activeProfileID {
            let projected = try project(configuration, id)
            await profiles.record(id, source: .manual, at: coordinator.currentTime)
            try await coordinator.replacePolicy(projected.effective, pending: .reevaluate)
            changes?.publish(.activeProfile)
        } else if profiles.dirty {
            await profiles.persist()
        }
        return profiles.profileState
    }

    /// Called by network discovery whenever the network changes. Records the observation, and, when automatic switching is
    /// on and the network is usable, activates the profile `ActiveProfileTracker.plan` picks for it, or turns the active one off. An
    /// unmatched network follows the answer for it, or else the unknown-network setting. Everything is saved to the encrypted state and announced.
    @discardableResult
    public func networkChanged(_ snapshot: NetworkSnapshot) async throws -> NetworkStatus {
        await acquire()
        defer { release() }
        return try await evaluateNetwork(snapshot)
    }
    /// Called with the lock held.
    private func evaluateNetwork(_ snapshot: NetworkSnapshot) async throws -> NetworkStatus {
        var plan = profiles.plan(for: snapshot, configuration: configuration, settings: enforced.settings)
        var kinds: Set<ChangeKind> = [.network]
        if let target = plan.target {
            if target.id == profiles.activeProfileID {
                plan.status.outcome = .unchanged
            } else {
                let projected = try project(configuration, target.id)
                plan.status.outcome = target.outcome
                let now = coordinator.currentTime
                plan.status.switchedAt = now
                profiles.setNetwork(plan.status)
                await profiles.record(target.id, source: .automatic, at: now)
                try await coordinator.replacePolicy(projected.effective, pending: .reevaluate)
                kinds.insert(.activeProfile)
                changes?.publish(kinds)
                return plan.status
            }
        }
        profiles.setNetwork(plan.status)
        await profiles.persist()
        changes?.publish(kinds)
        return plan.status
    }

    // MARK: prompt replies

    /// Answers a prompt, optionally storing the rule that came with the answer. The user's answer for this flow is
    /// final even when the rule cannot be saved (`ruleError`). An invalid rule rejects the whole reply and the
    /// prompt stays pending, so the person can correct it.
    public func respond(_ reply: PromptReply, principal: AgentPrincipal, as actor: ConfigurationActor) async throws -> PromptReplyResult {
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
        let candidate = try storeIt ? ConfigurationEdits.adding(rule, to: configuration) : configuration
        let projected = try project(candidate, profiles.activeProfileID)
        var remembered: [String]?
        if storeIt, reply.rememberIdentity != false { remembered = await rememberRequirements(of: prompt) }
        let decision = try await coordinator.respond(
            token: reply.token, action: reply.action, principal: principal, administrator: actor.isAdministrator, ruleID: storeIt ? rule.id : nil)
        guard storeIt else { return PromptReplyResult(decision: decision, ruleStored: false, ruleID: nil, revision: nil, ruleError: nil) }
        let newRevision: UInt64
        do { newRevision = try await save(projected) } catch {
            return PromptReplyResult(decision: decision, ruleStored: false, ruleID: rule.id, revision: nil, ruleError: ServiceReplyError.wire(for: error))
        }
        configuration = candidate
        revision = newRevision
        // The rule is saved from here on, so the reply says so even when the coordinator cannot apply it (BUG-SVC-08).
        var applyError: String?
        do { try await coordinator.replacePolicy(projected.effective, pending: .reevaluate) } catch { applyError = ServiceReplyError.wire(for: error) }
        changes?.publish(.configuration)
        return PromptReplyResult(
            decision: decision, ruleStored: true, ruleID: rule.id, revision: newRevision, ruleError: applyError, codeRequirementsStored: remembered)
    }

    /// Application change protection: takes the requirement while the flow's guard state exists (the provider retires it soon after
    /// the answer). nil without a guard; empty when it could not be stored.
    private func rememberRequirements(of prompt: Prompt) async -> [String]? {
        guard let guardian = coordinator.identityGuard else { return nil }
        do { return try await guardian.remember(flowID: prompt.flow.id).map(\.path) } catch {
            Log.error(.config, "Could not store a code requirement")
            return []
        }
    }

    // MARK: application change protection

    /// Every stored code requirement, newest key order. Empty without a guard.
    public func codeRequirements() async -> [CodeRequirementRecord] { await coordinator.identityGuard?.store.all() ?? [] }

    /// The alert's code-signature issue sub-panel (private research notes section 4.4). The prompt must carry an application
    /// change. Accepting a modification or disabling the check changes machine-wide trust data, so it needs an administrator (or
    /// "Allow Global Rule Editing"); denying only adds a deny rule and follows the ordinary rule authorization.
    public func resolveIdentityChange(_ reply: IdentityChangeReply, principal: AgentPrincipal, as actor: ConfigurationActor) async throws
        -> IdentityChangeResult
    {
        let protection = try changeProtection()
        try authorizer.authorize(.resolveIdentityChange, as: actor)
        let prompt = try await coordinator.pendingPrompt(token: reply.token, principal: principal, administrator: actor.isAdministrator)
        guard let change = prompt.identityChange else { throw ServiceError.invalidConfiguration("The prompt has no application change") }
        switch reply.action {
        case .acceptModification, .disableIdentityCheck:
            try authorizer.authorizeIdentityChange(reply.action, as: actor)
            let result = try await protection.trust(reply, flowID: prompt.flow.id, principal: principal, administrator: actor.isAdministrator)
            changes?.publish(.prompts)
            return result
        case .denyAnyConnection:
            let rule = try ConfigurationEdits.identityDenyRule(for: change, as: actor)
            let answered = try await respond(
                PromptReply(token: reply.token, action: .deny, rule: rule, rememberIdentity: false), principal: principal, as: actor)
            return IdentityChangeResult(
                action: reply.action, decision: answered.decision, prompt: nil, records: [], removedKeys: [],
                ruleID: answered.ruleStored ? answered.ruleID : nil, ruleError: answered.ruleError)
        }
    }

    /// Removes a stored requirement without a prompt (the identity check of that executable is off from now on).
    public func removeCodeRequirement(key: String, as actor: ConfigurationActor) async throws -> [CodeRequirementRecord] {
        let protection = try changeProtection()
        try authorizer.authorize(.removeCodeRequirement, as: actor)
        return try await protection.removeRequirement(key: key)
    }
    private func changeProtection() throws -> ApplicationChangeProtection {
        guard let guardian = coordinator.identityGuard else { throw ServiceReplyError.unavailable }
        return ApplicationChangeProtection(guardian: guardian, coordinator: coordinator)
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

    private func project(_ candidate: Configuration, _ active: String?) throws -> ProjectedConfiguration {
        do {
            return try ConfigurationProjection.project(
                candidate, activeProfileID: active, additionalLocalNetworkAddresses: enforced.settings.additionalLocalRanges,
                options: coordinator.engineOptions)
        } catch let error as PolicyError { throw ServiceError.invalidConfiguration(error.description) }
    }
}
