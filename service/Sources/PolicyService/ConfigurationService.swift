import Foundation
import Darwin
import PolicyCore
import PolicyWire

/// Projects the stored configuration onto the policy the engine actually evaluates. Moved here from the daemon
/// host so the live service and the host agree. Flows do not yet carry profile IDs, so only the active profile's
/// rules (and unscoped rules) are admitted.
public enum ConfigurationProjection {
    /// `additionalLocalNetworkAddresses` are the user's extra local-network ranges (setting `additionalLocalnetAddresses`).
    /// They are added to the policy's own `localNetworkAddresses`, which PolicyCore adds to its built-in set.
    public static func effectivePolicy(configuration: Configuration, activeProfileID: String?, additionalLocalNetworkAddresses: [String] = []) throws -> Policy
    {
        try configuration.validate()
        var policy = try configuration.policy(forProfile: activeProfileID)
        if !additionalLocalNetworkAddresses.isEmpty { policy.localNetworkAddresses = (policy.localNetworkAddresses ?? []) + additionalLocalNetworkAddresses }
        policy.rules = policy.rules.filter { $0.profileID == nil || $0.profileID == activeProfileID }.map { rule in
            var result = rule
            result.profileID = nil
            return result
        }
        _ = try PolicyEngine(policy: policy)
        return policy
    }
    public static func effectiveMode(configuration: Configuration, activeProfileID: String?) -> OperationMode {
        if let id = activeProfileID, let profile = configuration.profiles.first(where: { $0.id == id }) { return profile.mode }
        return configuration.policy.mode ?? .interactive
    }
}

/// Lifetime token source for `untilRestart` rules: the kernel boot time. Changes at every restart.
public enum BootIdentity {
    public static func current() -> String {
        var value = timeval()
        var size = MemoryLayout<timeval>.size
        var name: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        guard sysctl(&name, 2, &value, &size, nil, 0) == 0 else { return "boot:unknown" }
        return "boot:\(value.tv_sec).\(value.tv_usec)"
    }
}

/// Who is asking for a change, as far as the service can tell from the kernel-checked connection. nil in the
/// service's own calls (schedulers, tests) means "internal": no authorization checks.
public struct ConfigurationActor: Sendable {
    public let userID: UInt32
    /// In `configurationWriterUserIDs`, or any pinned user when the host set no list.
    public let isAdministrator: Bool
    public let origin: ClientOrigin
    public init(userID: UInt32, isAdministrator: Bool, origin: ClientOrigin = .direct) {
        self.userID = userID
        self.isAdministrator = isAdministrator
        self.origin = origin
    }
}

/// Owns the live configuration: the saved rules, groups, profiles and mode (through `EncryptedConfigurationStore`),
/// the opaque app settings (through `EncryptedSettingsStore`) and the active profile. Every change is validated
/// with `PolicyEngine`, saved, and only then given to the `PolicyCoordinator`. Changes are serialized; a caller's
/// `expectedRevision` must match, otherwise nothing happens (`ServiceError.revisionConflict`).
public actor ConfigurationService: ActiveProfileProviding {
    private let store: EncryptedConfigurationStore
    private let settingsStore: EncryptedSettingsStore?
    private var keyIdentifier: String
    private let coordinator: PolicyCoordinator
    private let traffic: TrafficStatsHub?
    private let stateStore: EncryptedSettingsStore?
    private var changes: ServiceChangeHub?
    /// Cross-checks provider reports when the filter-verification setting is on. Give it to the provider listener.
    public nonisolated let filterVerifier: FilterVerifier
    private var serviceSettings = ServiceSettings()
    private var state = ServiceState()
    private var stateRevision: UInt64 = 0
    private var stateDirty = false
    private var configuration: Configuration
    private var revision: UInt64
    private var settingsData = Data("{}".utf8)
    private var settingsRevision: UInt64 = 0
    private var activeProfileID: String?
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
        self.settingsStore = settingsStore
        self.keyIdentifier = keyIdentifier
        self.coordinator = coordinator
        self.traffic = traffic
        self.stateStore = stateStore
        self.changes = changes
        self.filterVerifier = filterVerifier ?? FilterVerifier(changes: changes)
        configuration = loaded.configuration
        revision = loaded.revision
        self.activeProfileID = activeProfileID
        state.activeProfileID = activeProfileID
        if let settingsStore, let stored = try await settingsStore.load() {
            guard (try? JSONSerialization.jsonObject(with: stored.data)) is [String: Any] else {
                throw ServiceError.invalidConfiguration("Stored settings are not a JSON object")
            }
            settingsData = stored.data
            settingsRevision = stored.revision
            var parsed = ServiceSettings(json: stored.data)
            let dropped = parsed.dropInvalidRanges()
            if !dropped.isEmpty {
                Log.error(
                    .config, "Saved settings: \(dropped.count) invalid additional local network range(s) ignored", detail: dropped.joined(separator: ", "))
            }
            serviceSettings = parsed
        }
        self.filterVerifier.setEnabled(serviceSettings.filterVerification)
        await coordinator.setControls(TrafficControls(serviceSettings))
        if let stateStore, let stored = try await stateStore.load() {
            guard let saved = try? WireCoding.decoder.decode(ServiceState.self, from: stored.data), saved.schema == ServiceState.schemaVersion else {
                throw ServiceError.invalidConfiguration("Stored service state is not readable")
            }
            stateRevision = stored.revision
            state = saved
            // A profile deleted since the state was written cannot be restored.
            let restored = saved.activeProfileID.flatMap { id in loaded.configuration.profiles.contains { $0.id == id } ? id : nil }
            self.activeProfileID = restored
            state.activeProfileID = restored
            state.source = restored == saved.activeProfileID ? .restored : .startup
        }
        // The coordinator was built before this service knew the saved profile or the extra ranges.
        if self.activeProfileID != activeProfileID || !serviceSettings.additionalLocalRanges.isEmpty {
            try await coordinator.replacePolicy(try project(configuration, self.activeProfileID), pending: .reevaluate)
        }
        await coordinator.setActiveProfileProvider(self)
    }

    /// Where configuration, settings, profile, network and verification changes are announced.
    public func setChangeHub(_ hub: ServiceChangeHub?) {
        changes = hub
        filterVerifier.setChangeHub(hub)
    }

    // MARK: serialization

    private func acquire() async {
        if busy { await withCheckedContinuation { waiters.append($0) } } else { busy = true }
    }
    private func release() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }

    // MARK: reads

    public func revisions() -> ConfigurationRevisions { ConfigurationRevisions(revision: revision, settingsRevision: settingsRevision) }
    /// The raw saved policy including every profile's rules. For schedulers; not what the engine evaluates.
    public func currentPolicy() -> Policy { configuration.policy }
    public func currentConfiguration() -> (configuration: Configuration, revision: UInt64) { (configuration, revision) }

    public func snapshot(includeBlocklistRules: Bool = true) -> ConfigurationSnapshot {
        var shown = configuration
        var omitted: [String: Int] = [:]
        if !includeBlocklistRules {
            let blocklists = Set((configuration.policy.groups ?? []).filter(\.isBlocklist).map(\.id))
            shown.policy.rules = configuration.policy.rules.filter { rule in
                guard let group = rule.groupID, blocklists.contains(group) else { return true }
                omitted[group, default: 0] += 1
                return false
            }
        }
        return ConfigurationSnapshot(
            revision: revision, settingsRevision: settingsRevision, configuration: shown, activeProfileID: activeProfileID,
            effectiveMode: ConfigurationProjection.effectiveMode(configuration: configuration, activeProfileID: activeProfileID), omittedRuleCounts: omitted)
    }
    public func settings() -> SettingsSnapshot { SettingsSnapshot(revision: settingsRevision, data: settingsData) }
    /// The enforced part of the settings, as parsed from the saved object.
    public func enforcedSettings() -> ServiceSettings { serviceSettings }
    /// What the DNS proxy reads at start (`ProviderRPC.dnsProxySettings`).
    public func dnsProxySettings() -> Data? { serviceSettings.dnsProxy }
    public func activeProfileState() -> ActiveProfileState {
        ActiveProfileState(profileID: activeProfileID, source: state.source, changedAt: state.changedAt, persisted: !stateDirty)
    }
    public func networkStatus() -> NetworkStatus { state.network ?? NetworkStatus() }
    /// Revisions and active profile, for change notifications.
    public func summary() -> (revisions: ConfigurationRevisions, activeProfileID: String?) { (revisions(), activeProfileID) }

    // MARK: authorization

    private func mayEditGlobal(_ actor: ConfigurationActor) -> Bool { actor.isAdministrator || serviceSettings.allowGlobalRuleEditing }

    /// Terminal and GUI-scripting origins need their setting. Applies to every write, whoever the user is.
    private func authorizeOrigin(_ actor: ConfigurationActor) throws {
        switch actor.origin {
        case .direct: return
        case .terminal: guard serviceSettings.allowTerminalAccess else { throw ServiceError.unauthorized }
        case .guiScripting: guard serviceSettings.allowGUIScripting else { throw ServiceError.unauthorized }
        }
    }
    /// A rule is the user's own, or global (applies to everyone). Own rules never need more than the pinned connection;
    /// global rules need an administrator unless "Allow Global Rule Editing" is on. Rules of another user, and rules
    /// that belong to a (shared) group, are the administrator's.
    private func mayEdit(_ rule: Rule, _ actor: ConfigurationActor) -> Bool {
        if actor.isAdministrator { return true }
        if let owner = rule.userID { return owner == actor.userID && rule.groupID == nil }
        return serviceSettings.allowGlobalRuleEditing
    }
    private func authorize(_ operations: [ConfigurationOperation], as actor: ConfigurationActor?) throws {
        guard let actor else { return }
        try authorizeOrigin(actor)
        guard !actor.isAdministrator else { return }
        for operation in operations {
            let allowed: Bool
            switch operation {
            case .upsertRule(let rule):
                allowed = mayEdit(rule, actor) && (configuration.policy.rules.first { $0.id == rule.id }.map { mayEdit($0, actor) } ?? true)
            case .deleteRule(let id), .setRuleEnabled(let id, _):
                allowed = configuration.policy.rules.first { $0.id == id }.map { mayEdit($0, actor) } ?? true
            case .upsertGroup, .deleteGroup, .replaceConfiguration: allowed = mayEditGlobal(actor)
            case .upsertProfile, .deleteProfile, .setOperationMode: allowed = false
            case .setActiveProfile: allowed = serviceSettings.allowProfileSwitching
            }
            guard allowed else { throw ServiceError.unauthorized }
        }
    }
    /// Origin check alone (terminal and GUI scripting settings), for administrator-only calls that store nothing.
    public func authorizeSubscriptionWriteOrigin(as actor: ConfigurationActor?) throws { if let actor { try authorizeOrigin(actor) } }
    /// Subscriptions are global rule groups.
    public func authorizeSubscriptionWrite(as actor: ConfigurationActor?) throws {
        guard let actor else { return }
        try authorizeOrigin(actor)
        guard mayEditGlobal(actor) else { throw ServiceError.unauthorized }
    }

    // MARK: configuration changes

    @discardableResult
    public func apply(_ change: ConfigurationChange, as actor: ConfigurationActor? = nil) async throws -> ConfigurationChangeResult {
        await acquire()
        defer { release() }
        guard change.expectedRevision == revision else { throw ServiceError.revisionConflict(current: revision) }
        guard !change.operations.isEmpty, change.operations.count <= ConfigurationWire.maximumOperations else {
            throw ServiceError.invalidConfiguration("1 to \(ConfigurationWire.maximumOperations) operations required")
        }
        try authorize(change.operations, as: actor)
        var candidate = configuration
        var active = activeProfileID
        var persist = false
        for operation in change.operations {
            if case .setActiveProfile = operation {} else { persist = true }
            try Self.mutate(&candidate, &active, operation)
        }
        if let id = active, !candidate.profiles.contains(where: { $0.id == id }) { throw ServiceError.invalidConfiguration("Unknown profile") }
        let effective = try project(candidate, active)
        let removed = Self.removedRuleIDs(from: configuration, to: candidate)
        var newRevision = revision
        if persist { newRevision = try await save(candidate) }
        // The saved state is authoritative; keep memory in step before the coordinator can fail (stopped).
        let profileChanged = active != activeProfileID
        configuration = candidate
        revision = newRevision
        activeProfileID = active
        if profileChanged { await recordProfile(active, source: .manual) }
        try await coordinator.replacePolicy(effective, pending: .reevaluate)
        if !removed.isEmpty { traffic?.forgetRules(Array(removed.prefix(200))) }
        var kinds = Set<ChangeKind>()
        if persist { kinds.insert(.configuration) }
        if profileChanged { kinds.insert(.activeProfile) }
        changes?.publish(kinds)
        Log.notice(.config, "Configuration changed (revision \(revision), \(change.operations.count) operation(s))")
        return ConfigurationChangeResult(
            revision: revision, activeProfileID: activeProfileID,
            effectiveMode: ConfigurationProjection.effectiveMode(configuration: configuration, activeProfileID: activeProfileID), removedRuleIDs: removed)
    }

    /// Replaces the rules of one group, for subscription updates. Unlike `apply` it works on whatever the latest
    /// revision is: the subscription's content is authoritative for its group, and nothing else is touched. An
    /// existing group keeps its own flags; a missing one is created from `creating`. A rule the user disabled
    /// stays disabled when the same rule ID comes back.
    @discardableResult
    public func replaceGroupRules(groupID: String, rules: [Rule], creating group: RuleGroup? = nil) async throws -> UInt64 {
        await acquire()
        defer { release() }
        var candidate = configuration
        var groups = candidate.policy.groups ?? []
        if !groups.contains(where: { $0.id == groupID }) {
            guard let group, group.id == groupID else { throw ServiceError.invalidConfiguration("Unknown group") }
            groups.append(group)
        }
        let previous = Dictionary(candidate.policy.rules.filter { $0.groupID == groupID }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        candidate.policy.groups = groups
        candidate.policy.rules.removeAll { $0.groupID == groupID }
        for var rule in rules {
            rule.groupID = groupID
            if previous[rule.id]?.enabled == false { rule.enabled = false }
            candidate.policy.rules.append(rule)
        }
        let effective = try project(candidate, activeProfileID)
        let newRevision = try await save(candidate)
        configuration = candidate
        revision = newRevision
        try await coordinator.replacePolicy(effective, pending: .reevaluate)
        changes?.publish(.configuration)
        return newRevision
    }

    // MARK: settings

    @discardableResult
    public func updateSettings(_ change: SettingsChange, as actor: ConfigurationActor? = nil) async throws -> UInt64 {
        await acquire()
        defer { release() }
        guard let settingsStore else { throw ServiceReplyError.unavailable }
        if let actor {
            try authorizeOrigin(actor)
            guard actor.isAdministrator else { throw ServiceError.unauthorized }
        }
        guard change.expectedRevision == settingsRevision else { throw ServiceError.revisionConflict(current: settingsRevision) }
        guard change.data.count <= ConfigurationWire.maximumSettingsBytes,
            (try? JSONSerialization.jsonObject(with: change.data)) is [String: Any]
        else { throw ServiceError.invalidConfiguration("Settings must be a JSON object up to \(ConfigurationWire.maximumSettingsBytes) bytes") }
        let parsed = ServiceSettings(json: change.data)
        try parsed.validateRanges()
        do { settingsRevision = try await settingsStore.save(change.data, expectedRevision: settingsRevision == 0 ? nil : settingsRevision) } catch let error
            as ConfigurationStoreError
        {
            if case .revisionConflict(_, let actual) = error { throw ServiceError.revisionConflict(current: actual ?? 0) }
            throw ServiceError.storageFailure
        } catch { throw ServiceError.storageFailure }
        settingsData = change.data
        Log.notice(.config, "Settings changed (revision \(settingsRevision))")
        let previous = serviceSettings
        serviceSettings = parsed
        filterVerifier.setEnabled(parsed.filterVerification)
        // Block-everything and Apple-programs apply to waiting prompts and to every flow admitted from now on, before anything else is announced.
        await coordinator.setControls(TrafficControls(parsed))
        changes?.publish(.settings)
        // Enforced settings that change what the engine evaluates or what discovery does take effect now.
        if parsed.additionalLocalRanges != previous.additionalLocalRanges {
            try await coordinator.replacePolicy(try project(configuration, activeProfileID), pending: .reevaluate)
        }
        let switchingChanged =
            parsed.automaticProfileSwitching
            && (!previous.automaticProfileSwitching || parsed.unknownNetwork != previous.unknownNetwork
                || parsed.unknownNetworkProfileID != previous.unknownNetworkProfileID)
        if switchingChanged, let last = state.network?.snapshot {
            _ = try? await evaluateNetwork(last)
        }
        return settingsRevision
    }

    // MARK: active profile and network

    /// Switches the active profile and keeps it across restarts. nil clears it. A person's choice: the next network
    /// change may switch again when automatic switching is on.
    @discardableResult
    public func setActiveProfile(_ id: String?, as actor: ConfigurationActor? = nil) async throws -> ActiveProfileState {
        await acquire()
        defer { release() }
        if let actor {
            try authorizeOrigin(actor)
            guard actor.isAdministrator || serviceSettings.allowProfileSwitching else { throw ServiceError.unauthorized }
        }
        if let id, !configuration.profiles.contains(where: { $0.id == id }) { throw ServiceError.invalidConfiguration("Unknown profile") }
        if id != activeProfileID {
            let effective = try project(configuration, id)
            activeProfileID = id
            await recordProfile(id, source: .manual)
            try await coordinator.replacePolicy(effective, pending: .reevaluate)
            changes?.publish(.activeProfile)
        } else if stateDirty {
            _ = await persistState()
        }
        return activeProfileState()
    }

    /// Called by network discovery whenever the network changes. Records the observation, and, when automatic switching is
    /// on and the network is usable, activates the profile `Configuration.automaticProfile(for:)` picks for it (our
    /// clone-specific selection: priority, then most specific match, then ID). An unmatched network follows the
    /// unknown-network setting. Everything is saved to the encrypted state and announced.
    @discardableResult
    public func networkChanged(_ snapshot: NetworkSnapshot) async throws -> NetworkStatus {
        await acquire()
        defer { release() }
        return try await evaluateNetwork(snapshot)
    }
    private func evaluateNetwork(_ snapshot: NetworkSnapshot) async throws -> NetworkStatus {
        var status = NetworkStatus(snapshot: snapshot, matchedProfileID: nil, outcome: nil, switchedAt: state.network?.switchedAt)
        var target: (id: String, outcome: NetworkSwitchOutcome)?
        if !snapshot.satisfied {
            status.outcome = .offline
        } else if !serviceSettings.automaticProfileSwitching {
            status.outcome = .disabled
        } else if let profile = configuration.automaticProfile(for: snapshot.context) {
            status.matchedProfileID = profile.id
            target = (profile.id, .switched)
        } else if serviceSettings.unknownNetwork == .activate, let id = serviceSettings.unknownNetworkProfileID,
            configuration.profiles.contains(where: { $0.id == id })
        {
            status.matchedProfileID = id
            target = (id, .unknownNetworkProfile)
        } else {
            status.outcome = .noMatch
        }
        var kinds: Set<ChangeKind> = [.network]
        if let target {
            if target.id == activeProfileID {
                status.outcome = .unchanged
            } else {
                let effective = try project(configuration, target.id)
                activeProfileID = target.id
                status.outcome = target.outcome
                status.switchedAt = coordinator.currentTime
                state.network = status
                await recordProfile(target.id, source: .automatic)
                try await coordinator.replacePolicy(effective, pending: .reevaluate)
                kinds.insert(.activeProfile)
                changes?.publish(kinds)
                return status
            }
        }
        state.network = status
        _ = await persistState()
        changes?.publish(kinds)
        return status
    }

    /// Records the new active profile in the state and writes it. Called with the serialization lock held.
    private func recordProfile(_ id: String?, source: ActiveProfileSource) async {
        state.activeProfileID = id
        state.source = source
        state.changedAt = coordinator.currentTime
        _ = await persistState()
    }
    private func persistState() async -> Bool {
        guard let stateStore else {
            stateDirty = false
            return true
        }
        do {
            let data = try WireCoding.encoder.encode(state)
            stateRevision = try await stateStore.save(data, expectedRevision: stateRevision == 0 ? nil : stateRevision)
            stateDirty = false
            return true
        } catch {
            stateDirty = true
            return false
        }
    }

    // MARK: prompt replies

    /// Answers a prompt, optionally storing the rule that came with the answer. The user's answer for this flow is
    /// final even when the rule cannot be saved (`ruleError`). An invalid rule rejects the whole reply and the
    /// prompt stays pending, so the person can correct it.
    public func respond(_ reply: PromptReply, principal: AgentPrincipal, as actor: ConfigurationActor? = nil) async throws -> PromptReplyResult {
        guard reply.action != .ask else { throw ServiceError.invalidResponse }
        guard var rule = reply.rule else {
            let decision = try await coordinator.respond(token: reply.token, action: reply.action, principal: principal)
            return PromptReplyResult(decision: decision, ruleStored: false, ruleID: nil, revision: nil, ruleError: nil)
        }
        await acquire()
        defer { release() }
        if let actor {
            try authorizeOrigin(actor)
            if rule.lifetime?.kind != .once { guard mayEdit(rule, actor) else { throw ServiceError.unauthorized } }
        }
        let prompt = try await coordinator.pendingPrompt(token: reply.token, principal: principal)
        guard rule.action == reply.action else { throw ServiceError.invalidConfiguration("Rule action must match the reply") }
        if rule.id.isEmpty { rule.id = "prompt-\(UUID().uuidString.lowercased())" }
        var storeIt = true
        if let lifetime = rule.lifetime {
            let expected: String?
            switch lifetime.kind {
            case .forever, .untilDate: expected = lifetime.token
            case .once:
                storeIt = false
                expected = lifetime.token
            case .untilProcessExit: expected = prompt.flow.process.instanceID
            case .untilLogout, .untilLogin: expected = prompt.flow.loginSessionID
            case .untilRestart: expected = prompt.flow.bootID
            }
            if [.untilProcessExit, .untilLogout, .untilLogin, .untilRestart].contains(lifetime.kind) {
                // The token comes from the service's own view of the prompted flow, never from the caller.
                guard let expected, lifetime.token == nil || lifetime.token == expected else {
                    throw ServiceError.invalidConfiguration("Lifetime token does not belong to this connection")
                }
                rule.lifetime?.token = expected
            }
        }
        var candidate = configuration
        if storeIt {
            guard !candidate.policy.rules.contains(where: { $0.id == rule.id }) else {
                throw ServiceError.invalidConfiguration("A rule with this ID already exists")
            }
            candidate.policy.rules.append(rule)
        }
        let effective = try project(candidate, activeProfileID)
        // Application change protection: take the requirement while the flow's guard state exists (the provider retires it soon after the answer).
        var remembered: [String]?
        if storeIt, reply.rememberIdentity != false, let guardian = coordinator.identityGuard {
            do { remembered = try await guardian.remember(flowID: prompt.flow.id).map(\.path) } catch {
                remembered = []
                Log.error(.config, "Could not store a code requirement")
            }
        }
        let decision = try await coordinator.respond(token: reply.token, action: reply.action, principal: principal, ruleID: storeIt ? rule.id : nil)
        guard storeIt else { return PromptReplyResult(decision: decision, ruleStored: false, ruleID: nil, revision: nil, ruleError: nil) }
        let newRevision: UInt64
        do { newRevision = try await save(candidate) } catch {
            return PromptReplyResult(decision: decision, ruleStored: false, ruleID: rule.id, revision: nil, ruleError: ServiceReplyError.wire(for: error))
        }
        configuration = candidate
        revision = newRevision
        // The rule is saved from here on, so the reply says so even when the coordinator cannot apply it (BUG-SVC-08).
        var applyError: String?
        do { try await coordinator.replacePolicy(effective, pending: .reevaluate) } catch { applyError = ServiceReplyError.wire(for: error) }
        changes?.publish(.configuration)
        return PromptReplyResult(
            decision: decision, ruleStored: true, ruleID: rule.id, revision: newRevision, ruleError: applyError, codeRequirementsStored: remembered)
    }

    // MARK: application change protection

    /// Every stored code requirement, newest key order. Empty without a guard.
    public func codeRequirements() async -> [CodeRequirementRecord] { await coordinator.identityGuard?.store.all() ?? [] }

    /// The alert's code-signature issue sub-panel (private research notes section 4.4). The prompt must carry an application
    /// change. Accepting a modification or disabling the check changes machine-wide trust data, so it needs an administrator (or
    /// "Allow Global Rule Editing"); denying only adds a deny rule and follows the ordinary rule authorization.
    public func resolveIdentityChange(_ reply: IdentityChangeReply, principal: AgentPrincipal, as actor: ConfigurationActor? = nil) async throws
        -> IdentityChangeResult
    {
        guard let guardian = coordinator.identityGuard else { throw ServiceReplyError.unavailable }
        if let actor { try authorizeOrigin(actor) }
        let prompt = try await coordinator.pendingPrompt(token: reply.token, principal: principal)
        guard let change = prompt.identityChange else { throw ServiceError.invalidConfiguration("The prompt has no application change") }
        let flowID = prompt.flow.id
        switch reply.action {
        case .acceptModification, .disableIdentityCheck:
            if let actor { guard mayEditGlobal(actor) else { throw ServiceError.unauthorized } }
            var records: [CodeRequirementRecord] = []
            var removed: [String] = []
            do {
                if reply.action == .acceptModification {
                    records = try await guardian.acceptModification(flowID: flowID)
                } else {
                    removed = try await guardian.disableCheck(flowID: flowID)
                }
            } catch let error as CodeRequirementStoreError {
                throw error == .storageFailure ? ServiceError.storageFailure : ServiceError.invalidConfiguration("Code requirement rejected")
            }
            guard let assessment = await guardian.assessment(forFlow: flowID) else { throw ServiceError.stalePrompt }
            let evaluation = try await coordinator.resolveIdentityPrompt(token: reply.token, principal: principal, assessment: assessment)
            var result = IdentityChangeResult(
                action: reply.action, decision: nil, prompt: nil, records: records, removedKeys: removed, ruleID: nil, ruleError: nil)
            switch evaluation {
            case .decided(let decision): result.decision = decision
            case .pending(let remaining): result.prompt = remaining
            }
            changes?.publish(.prompts)
            return result
        case .denyAnyConnection:
            guard let subject = change.subjects.first else { throw ServiceError.invalidConfiguration("The prompt has no changed program") }
            var rule = Rule(id: "identity-deny-\(UUID().uuidString.lowercased())", action: .deny, priority: 2)
            rule.notes = "Deny Any Connection after an application change"
            let pattern = IdentityPattern(path: subject.path)
            if subject.role == .process { rule.process = pattern } else { rule.helper = pattern }
            if let actor, !actor.isAdministrator { rule.userID = actor.userID }
            let answered = try await respond(
                PromptReply(token: reply.token, action: .deny, rule: rule, rememberIdentity: false), principal: principal, as: actor)
            return IdentityChangeResult(
                action: reply.action, decision: answered.decision, prompt: nil, records: [], removedKeys: [],
                ruleID: answered.ruleStored ? answered.ruleID : nil, ruleError: answered.ruleError)
        }
    }

    /// Removes a stored requirement without a prompt (the identity check of that executable is off from now on).
    public func removeCodeRequirement(key: String, as actor: ConfigurationActor? = nil) async throws -> [CodeRequirementRecord] {
        guard let guardian = coordinator.identityGuard else { throw ServiceReplyError.unavailable }
        if let actor {
            try authorizeOrigin(actor)
            guard mayEditGlobal(actor) else { throw ServiceError.unauthorized }
        }
        do { guard try await guardian.store.remove(key: key) else { throw ServiceError.invalidConfiguration("Unknown code requirement") } } catch let error
            as CodeRequirementStoreError
        { throw error == .storageFailure ? ServiceError.storageFailure : ServiceError.invalidConfiguration("Code requirement rejected") }
        Log.notice(.config, "Code requirement removed")
        return await guardian.store.all()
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
    /// later store fails, the ones already rewritten are rewritten back under the old key.
    public func recrypt(_ request: RecryptRequest, as actor: ConfigurationActor? = nil) async throws -> RecryptResult {
        await acquire()
        defer { release() }
        if let actor {
            try authorizeOrigin(actor)
            guard actor.isAdministrator else { throw ServiceError.unauthorized }
        }
        guard request.expectedRevision == revision else { throw ServiceError.revisionConflict(current: revision) }
        let new = request.newKeyIdentifier
        let old = keyIdentifier
        guard !new.isEmpty, new.utf8.count <= 128, !new.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }), new != old else {
            throw ServiceError.invalidConfiguration("A different, valid key identifier is required")
        }
        var rewritten: [String] = []
        let guardStore = coordinator.identityGuard?.store
        let oldSettingsRevision = settingsRevision
        let oldStateRevision = stateRevision
        var newRevision = revision
        do {
            newRevision = try await store.save(configuration, keyIdentifier: new, expectedRevision: revision)
            rewritten.append("configuration")
            if let settingsStore {
                let value = try await settingsStore.rekey(to: new, expectedRevision: settingsRevision == 0 ? nil : settingsRevision)
                if value > 0 {
                    settingsRevision = value
                    rewritten.append("settings")
                }
            }
            if let stateStore {
                let value = try await stateStore.rekey(to: new, expectedRevision: stateRevision == 0 ? nil : stateRevision)
                if value > 0 {
                    stateRevision = value
                    rewritten.append("state")
                }
            }
            if let guardStore { if try await guardStore.rekey(to: new) { rewritten.append("codeRequirements") } }
            if let keyRotationHandler { try await keyRotationHandler(new) }
        } catch {
            // Back under the old key, newest first. Best effort: a store that cannot be rewritten back still opens with the new key.
            if rewritten.contains("codeRequirements"), let guardStore { await guardStore.rekeyBack(to: old) }
            if rewritten.contains("state"), let stateStore,
                let value = try? await stateStore.rekey(to: old, expectedRevision: stateRevision == 0 ? nil : stateRevision)
            {
                stateRevision = value > 0 ? value : oldStateRevision
            }
            if rewritten.contains("settings"), let settingsStore,
                let value = try? await settingsStore.rekey(to: old, expectedRevision: settingsRevision == 0 ? nil : settingsRevision)
            {
                settingsRevision = value > 0 ? value : oldSettingsRevision
            }
            if rewritten.contains("configuration"), let value = try? await store.save(configuration, keyIdentifier: old, expectedRevision: newRevision) {
                revision = value
            }
            Log.error(.config, "Re-encryption failed and was rolled back", detail: "\(error)")
            if let reply = error as? ServiceReplyError { throw reply }
            if let known = error as? ConfigurationStoreError {
                if case .revisionConflict(_, let actual) = known { throw ServiceError.revisionConflict(current: actual ?? 0) }
                if known == .invalidKey { throw ServiceError.invalidConfiguration("Unknown or unusable key") }
            }
            throw ServiceError.storageFailure
        }
        keyIdentifier = new
        revision = newRevision
        await settingsStore?.adoptKeyIdentifier(new)
        await stateStore?.adoptKeyIdentifier(new)
        await guardStore?.adopt(new)
        Log.notice(.config, "Configuration re-encrypted under a new key", detail: "\(old) -> \(new)")
        changes?.publish([.configuration, .settings])
        return RecryptResult(keyIdentifier: new, previousKeyIdentifier: old, revision: revision, settingsRevision: settingsRevision, rewritten: rewritten)
    }

    // MARK: internals

    private func save(_ candidate: Configuration) async throws -> UInt64 {
        do { return try await store.save(candidate, keyIdentifier: keyIdentifier, expectedRevision: revision) } catch let error as ConfigurationStoreError {
            if case .revisionConflict(_, let actual) = error { throw ServiceError.revisionConflict(current: actual ?? 0) }
            throw ServiceError.storageFailure
        } catch let error as PolicyError { throw ServiceError.invalidConfiguration(error.description) } catch { throw ServiceError.storageFailure }
    }

    private func project(_ candidate: Configuration, _ active: String?) throws -> Policy {
        do {
            return try ConfigurationProjection.effectivePolicy(
                configuration: candidate, activeProfileID: active, additionalLocalNetworkAddresses: serviceSettings.additionalLocalRanges)
        } catch let error as PolicyError { throw ServiceError.invalidConfiguration(error.description) }
    }

    private static func removedRuleIDs(from old: Configuration, to new: Configuration) -> [String] {
        let remaining = Set(new.policy.rules.map(\.id))
        return old.policy.rules.map(\.id).filter { !remaining.contains($0) }
    }

    private static func mutate(_ configuration: inout Configuration, _ active: inout String?, _ operation: ConfigurationOperation) throws {
        switch operation {
        case .upsertRule(let rule):
            guard !rule.id.isEmpty else { throw ServiceError.invalidConfiguration("Rule ID is empty") }
            if let index = configuration.policy.rules.firstIndex(where: { $0.id == rule.id }) {
                configuration.policy.rules[index] = rule
            } else {
                configuration.policy.rules.append(rule)
            }
        case .deleteRule(let id):
            guard configuration.policy.rules.contains(where: { $0.id == id }) else { throw ServiceError.invalidConfiguration("Unknown rule") }
            configuration.policy.rules.removeAll { $0.id == id }
        case .setRuleEnabled(let id, let enabled):
            guard let index = configuration.policy.rules.firstIndex(where: { $0.id == id }) else { throw ServiceError.invalidConfiguration("Unknown rule") }
            configuration.policy.rules[index].enabled = enabled
        case .upsertGroup(let group):
            var groups = configuration.policy.groups ?? []
            if let index = groups.firstIndex(where: { $0.id == group.id }) { groups[index] = group } else { groups.append(group) }
            configuration.policy.groups = groups
        case .deleteGroup(let id, let deleteRules):
            guard (configuration.policy.groups ?? []).contains(where: { $0.id == id }) else { throw ServiceError.invalidConfiguration("Unknown group") }
            if deleteRules { configuration.policy.rules.removeAll { $0.groupID == id } }
            configuration.policy.groups?.removeAll { $0.id == id }
        case .upsertProfile(let profile):
            if let index = configuration.profiles.firstIndex(where: { $0.id == profile.id }) {
                configuration.profiles[index] = profile
            } else {
                configuration.profiles.append(profile)
            }
        case .deleteProfile(let id):
            guard configuration.profiles.contains(where: { $0.id == id }) else { throw ServiceError.invalidConfiguration("Unknown profile") }
            configuration.profiles.removeAll { $0.id == id }
            if active == id { active = nil }
        case .setOperationMode(let mode): configuration.policy.mode = mode
        case .setActiveProfile(let id): active = id
        case .replaceConfiguration(let replacement):
            configuration = replacement
            if let id = active, !replacement.profiles.contains(where: { $0.id == id }) { active = nil }
        }
    }
}
