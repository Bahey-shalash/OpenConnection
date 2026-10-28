import Foundation
import PolicyCore

public enum ServiceError: Error, Equatable {
    case stopped, flowIdentityConflict, promptLimit, unauthorized, invalidResponse, stalePrompt
    /// Optimistic-concurrency failure; `current` is the revision the caller should re-read.
    case revisionConflict(current: UInt64)
    /// A configuration change or reply rule failed validation. The message is safe to show to the user.
    case invalidConfiguration(String)
    /// The change was valid but could not be saved; nothing was applied.
    case storageFailure
    /// A prompt can only be cancelled once the service has seen its process end.
    case processStillRunning
    /// The traffic statistics store is not usable. `rollback` when an older copy of it was detected.
    case statisticsUnavailable(rollback: Bool)
    /// A prompt that carries an application change cannot be allowed until the change is resolved (accepted or the check disabled).
    case identityChangePending
}
/// The service's trusted wall clock. Production uses `Date()`; tests inject a controllable one.
public typealias ServiceClock = @Sendable () -> Date

/// Why a flow reached its final decision.
public enum DecisionSource: String, Codable, Sendable {
    case policy, userResponse, promptExpired, policyChanged, serviceStopped
    /// The user cancelled a prompt whose process had already ended. The flow is dead; no verdict was ever chosen.
    case cancelled
}
/// A flow's final decision, delivered once per flow in the order the coordinator made them.
public struct DecisionEvent: Sendable {
    public let flow: Flow
    public let decision: ServiceDecision
    public let source: DecisionSource
    public let at: Date
}
/// Receives final decisions synchronously from inside the coordinator actor. Implementations must not block
/// and must not call back into the coordinator; hand the event to a queue.
public protocol DecisionObserver: Sendable { func decisionMade(_ event: DecisionEvent) }

/// What a provider-role call may learn about the active profile (see `ProviderRPC.activeDNSProfile`).
public protocol ActiveProfileProviding: Sendable {
    func activeProfileState() async -> ActiveProfileState
}
private enum RuleAttribution { case keep, set(String?) }
/// What happens to prompts that are still waiting when the policy is replaced.
public enum PendingPolicyChange: Sendable {
    /// Existing behaviour: every waiting prompt is denied.
    case deny
    /// Re-evaluate each waiting flow against the new policy. Flows the new policy decides are finished with that
    /// decision; flows that still ask stay pending with their original deadline.
    case reevaluate
}
public struct AgentPrincipal: Codable, Equatable, Sendable {
    public let userID: UInt32
    public let sessionID: String
    /// Construct only from an authenticated platform connection, never a decoded caller claim.
    public init(userID: UInt32, sessionID: String) {
        self.userID = userID
        self.sessionID = sessionID
    }
}
public struct Prompt: Codable, Sendable {
    public let token: UUID
    public let flow: Flow
    public let principal: AgentPrincipal
    public let ruleID: String?
    public let hideFromMonitor: Bool
    public var policyEvidence: Decision? = nil
    /// True once the service has seen the connecting process end (decided from the flow's audit-token identity). Such a
    /// prompt can be cancelled. nil in prompts from older services.
    public var processEnded: Bool? = nil
    /// Set when the flow was sent to the alert because a stored code requirement is not satisfied (spec row 21). The alert
    /// then shows the code-signature issue sub-panel instead of the reply buttons. An allow reply is refused while it is set.
    public var identityChange: IdentityChange? = nil
    /// The socket owner's parent processes, nearest first (pid and kernel path, at most 8, ending at launchd when reached), gathered by the
    /// service from the kernel when the prompt was raised. nil when unavailable and in prompts from older services.
    public var ancestry: [ProcessAncestor]? = nil
}
public struct ServiceDecision: Codable, Sendable {
    public let flowID: String
    public let action: Action
    public let ruleID: String?
    public let reason: String
    public let hideFromMonitor: Bool
    public var policyEvidence: Decision? = nil
}
public enum Evaluation: Sendable { case decided(ServiceDecision), pending(Prompt) }

/// Original service state machine. IPC authentication and OS identity resolution are platform duties.
/// Each flow is immutable after admission; an identifier cannot be reused to change identity/destination.
public actor PolicyCoordinator {
    private struct Record {
        var fingerprint: Data
        var evaluation: Evaluation
    }
    private var engine: PolicyEngine
    /// Rebuilt with the engine at every policy change (profile switch, rule edit, subscription update), so it always matches `engine`.
    private var dnsBlocker: DNSBlockMatcher
    private var records: [String: Record] = [:]
    private var pending: [UUID: String] = [:]
    private var deadlines: [UUID: Date] = [:]
    private var providerOwners: [String: UUID] = [:]
    private var stopped = false
    private let maximumFlows: Int
    private let maximumPending: Int
    private let askDuration: TimeInterval
    private let clock: ServiceClock
    private let observer: (any DecisionObserver)?
    private let liveness: any ProcessLivenessChecking
    private var changes: ServiceChangeHub?
    /// Application change protection. nil switches it off (existing behaviour).
    public nonisolated let identityGuard: ApplicationIdentityGuard?
    private var profileProvider: (any ActiveProfileProviding)?
    /// Prompts whose process the service has seen end. A process instance never comes back, so this only grows
    /// until the prompt is finished.
    private var endedProcessPrompts = Set<UUID>()
    /// LuLu-style switches (`TrafficControls`); the configuration service pushes the saved settings with `setControls`.
    private var controls = TrafficControls()
    private let appleVerifier: any ApplePlatformVerifying
    private let ancestryProvider: any ProcessAncestryProviding
    private let blockAllExemptions: BlockAllExemptions

    public init(
        policy: Policy, maximumFlows: Int = 10_000, maximumPending: Int = 256, askDuration: TimeInterval = 30,
        clock: @escaping ServiceClock = { Date() }, observer: (any DecisionObserver)? = nil,
        liveness: any ProcessLivenessChecking = AuditTokenLiveness(), changes: ServiceChangeHub? = nil,
        identityGuard: ApplicationIdentityGuard? = nil, appleVerifier: any ApplePlatformVerifying = AuditTokenAppleVerifier(),
        ancestry: any ProcessAncestryProviding = KernelProcessAncestry(), blockAllExemptions: BlockAllExemptions = BlockAllExemptions()
    ) throws {
        guard maximumFlows > 0, maximumPending > 0, maximumPending <= maximumFlows,
            askDuration.isFinite, askDuration > 0
        else { throw PolicyError.invalid("Invalid service limits") }
        let built = try PolicyEngine(policy: policy, options: Self.engineOptions(guarded: identityGuard != nil))
        engine = built
        dnsBlocker = DNSBlockMatcher(engine: built)
        self.identityGuard = identityGuard
        self.maximumFlows = maximumFlows
        self.maximumPending = maximumPending
        self.askDuration = askDuration
        self.clock = clock
        self.observer = observer
        self.liveness = liveness
        self.changes = changes
        self.appleVerifier = appleVerifier
        self.ancestryProvider = ancestry
        self.blockAllExemptions = blockAllExemptions
    }

    private static func engineOptions(guarded: Bool) -> PolicyEngine.Options {
        var options = PolicyEngine.Options()
        // With a guard the adapter supplies stored-requirement states, so row 21 is modelled (default off in PolicyCore).
        options.alertOnUnsatisfiedStoredRequirement = guarded
        return options
    }
    /// The configuration service registers itself here so provider-role calls can read the active profile.
    public func setActiveProfileProvider(_ provider: (any ActiveProfileProviding)?) { profileProvider = provider }
    public func activeProfileProvider() -> (any ActiveProfileProviding)? { profileProvider }

    /// Where prompt changes (new, answered, expired, cancelled, process ended) are announced.
    public func setChangeHub(_ hub: ServiceChangeHub?) { changes = hub }

    /// The service's trusted time. Every default `now` below comes from here, not from a caller.
    public nonisolated var currentTime: Date { clock() }

    public func evaluate(_ flow: Flow, principal: AgentPrincipal, now: Date? = nil, identityChange: IdentityChange? = nil) throws -> Evaluation {
        let now = now ?? clock()
        guard !stopped else { throw ServiceError.stopped }
        guard principal.userID == flow.userID, flow.loginSessionID == principal.sessionID else { throw ServiceError.unauthorized }
        expire(at: now)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .millisecondsSince1970
        let fingerprint = try encoder.encode(flow)
        if let existing = records[flow.id] {
            guard existing.fingerprint == fingerprint else { throw ServiceError.flowIdentityConflict }
            return existing.evaluation
        }
        guard records.count < maximumFlows else { throw ServiceError.promptLimit }
        if let denied = blockAllDecision(for: flow) {
            // Block everything: no rule is consulted and nothing is stored as a rule.
            observer?.decisionMade(DecisionEvent(flow: flow, decision: denied, source: .policy, at: now))
            Log.debug(
                .policy, "Decision deny (Block All Traffic)", detail: "\(flow.process.path) -> \(flow.remoteAddress):\(flow.remotePort.map(String.init) ?? "-")"
            )
            records[flow.id] = Record(fingerprint: fingerprint, evaluation: .decided(denied))
            return .decided(denied)
        }
        let decision = engine.evaluate(flow)
        let evaluation: Evaluation
        if let allowed = overlayAllowance(decision, flow: flow, identityChange: identityChange) {
            evaluation = .decided(allowed)
            observer?.decisionMade(DecisionEvent(flow: flow, decision: allowed, source: .policy, at: now))
            Log.debug(
                .policy, "Decision allow (Apple program)", detail: "\(flow.process.path) -> \(flow.remoteAddress):\(flow.remotePort.map(String.init) ?? "-")")
        } else if decision.action == .ask {
            // Overload has an explicit denied result; it does not silently become an allow.
            if pending.count >= maximumPending {
                let denied = ServiceDecision(
                    flowID: flow.id, action: .deny, ruleID: decision.ruleID, reason: "Pending prompt limit reached", hideFromMonitor: decision.hideFromMonitor,
                    policyEvidence: decision)
                evaluation = .decided(denied)
                observer?.decisionMade(DecisionEvent(flow: flow, decision: denied, source: .policy, at: now))
            } else {
                let prompt = Prompt(
                    token: UUID(), flow: flow, principal: principal, ruleID: decision.ruleID, hideFromMonitor: decision.hideFromMonitor,
                    policyEvidence: decision, identityChange: identityChange,
                    ancestry: ancestryProvider.ancestors(ofInstanceID: (flow.helper ?? flow.process).instanceID ?? ""))
                pending[prompt.token] = flow.id
                deadlines[prompt.token] = now.addingTimeInterval(askDuration)
                evaluation = .pending(prompt)
                changes?.publish(.prompts)
                Log.info(.prompts, "Prompt created", detail: "\(flow.process.path) -> \(flow.remoteAddress)")
            }
        } else {
            let decided = ServiceDecision(
                flowID: flow.id, action: decision.action, ruleID: decision.ruleID, reason: decision.reason, hideFromMonitor: decision.hideFromMonitor,
                policyEvidence: decision)
            evaluation = .decided(decided)
            observer?.decisionMade(DecisionEvent(flow: flow, decision: decided, source: .policy, at: now))
            Log.debug(
                .policy, "Decision \(decision.action.rawValue)",
                detail: "\(flow.process.path) -> \(flow.remoteAddress):\(flow.remotePort.map(String.init) ?? "-") rule \(decision.ruleID ?? "-")")
        }
        records[flow.id] = Record(fingerprint: fingerprint, evaluation: evaluation)
        return evaluation
    }

    /// Atomically binds a flow to one authenticated provider connection generation.
    public func evaluateProvider(_ flow: Flow, principal: AgentPrincipal, owner: UUID, now: Date? = nil, identityChange: IdentityChange? = nil) throws
        -> Evaluation
    {
        guard providerOwners[flow.id] == nil || providerOwners[flow.id] == owner else { throw ServiceError.flowIdentityConflict }
        let result = try evaluate(flow, principal: principal, now: now, identityChange: identityChange)
        providerOwners[flow.id] = owner
        return result
    }
    public func providerDecision(for flowID: String, owner: UUID, now: Date? = nil) throws -> ServiceDecision? {
        guard providerOwners[flowID] == owner else { throw ServiceError.unauthorized }
        return decision(for: flowID, now: now)
    }
    @discardableResult public func retireProvider(flowID: String, owner: UUID) -> Bool {
        guard providerOwners[flowID] == owner else { return false }
        retire(flowID: flowID)
        return true
    }

    /// Whether the DNS proxy may answer `name` itself for this process (see `DNSBlockMatcher`). Uses the policy in force now.
    public func dnsBlockDecision(name: String, process: ProcessIdentity?, userID: UInt32?, loginSessionID: String?, bootID: String?) -> DNSBlockDecision? {
        dnsBlocker.decision(name: name, process: process, userID: userID, now: clock(), bootID: bootID, loginSessionID: loginSessionID)
    }

    // MARK: LuLu-style switches

    /// The enforced settings. Applies at once: with block-everything on, waiting prompts that are not exempt are denied; with Apple programs
    /// allowed, waiting prompts of Apple programs that no rule matched are allowed. Decisions already made stay as they were.
    public func setControls(_ new: TrafficControls) {
        guard new != controls else { return }
        controls = new
        guard !stopped else { return }
        let now = clock()
        for token in pending.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
            guard let id = pending[token], case .pending(let prompt) = records[id]?.evaluation else { continue }
            if let denied = blockAllDecision(for: prompt.flow) {
                _ = finish(
                    token: token, action: .deny, reason: denied.reason, source: .policyChanged, now: now, ruleID: .set(nil),
                    hideFromMonitor: denied.hideFromMonitor)
            } else if let evidence = prompt.policyEvidence, let allowed = appleAllowance(evidence, flow: prompt.flow, identityChange: prompt.identityChange) {
                _ = finish(
                    token: token, action: .allow, reason: allowed.reason, source: .policyChanged, now: now, ruleID: .set(nil),
                    hideFromMonitor: allowed.hideFromMonitor, evidence: evidence)
            }
        }
        Log.notice(
            .policy, "Traffic controls: allow Apple programs \(new.allowApplePrograms ? "on" : "off"), block all traffic \(new.blockAllTraffic ? "on" : "off")")
    }
    public func currentControls() -> TrafficControls { controls }

    /// The deny for a flow while "block everything" is on, nil when it is off or the flow is exempt (`BlockAllExemptions`).
    private func blockAllDecision(for flow: Flow) -> ServiceDecision? {
        guard controls.blockAllTraffic, !blockAllExemptions.exempts(flow) else { return nil }
        return ServiceDecision(flowID: flow.id, action: .deny, ruleID: nil, reason: TrafficControls.blockedReason, hideFromMonitor: false)
    }
    /// OpenConnection's own connections that no rule covers (its location lookup, map tiles fetched by the app, list
    /// downloads, the DNS proxy's resolvers) are allowed whatever the mode, as the reference treats its own processes. A rule
    /// written for them still wins, and the processes are recognised only by validated signature facts (`BlockAllExemptions`).
    /// Like the Apple overlay, it steps aside for an application change: an identity change or an unsatisfied stored requirement.
    private func ownAllowance(_ decision: Decision, flow: Flow, identityChange: IdentityChange?) -> ServiceDecision? {
        guard decision.noRuleMatched == true, decision.action != .allow, Self.identityUnchanged(decision, flow: flow, identityChange: identityChange),
            ([flow.process] + (flow.helper.map { [$0] } ?? [])).allSatisfy(blockAllExemptions.exempts)
        else { return nil }
        return ServiceDecision(
            flowID: flow.id, action: .allow, ruleID: nil, reason: TrafficControls.ownTrafficReason, hideFromMonitor: decision.hideFromMonitor,
            policyEvidence: decision)
    }
    /// The allow for a flow that no rule matched when "allow Apple programs" is on and the process (and helper) is Apple's. Rules, blocklists, an
    /// identity change and an unsatisfied stored requirement all keep their outcome: the engine says no rule matched only when none did.
    private func appleAllowance(_ decision: Decision, flow: Flow, identityChange: IdentityChange?) -> ServiceDecision? {
        guard controls.allowApplePrograms, decision.noRuleMatched == true, decision.action != .allow,
            Self.identityUnchanged(decision, flow: flow, identityChange: identityChange)
        else { return nil }
        guard ([flow.process] + (flow.helper.map { [$0] } ?? [])).allSatisfy({ $0.instanceID.map(appleVerifier.isAppleProgram) ?? false }) else { return nil }
        return ServiceDecision(
            flowID: flow.id, action: .allow, ruleID: nil, reason: TrafficControls.appleAllowedReason, hideFromMonitor: decision.hideFromMonitor,
            policyEvidence: decision)
    }
    /// No identity change and no unsatisfied stored requirement, so an overlay may allow the flow.
    private static func identityUnchanged(_ decision: Decision, flow: Flow, identityChange: IdentityChange?) -> Bool {
        identityChange == nil && decision.warnings?.contains(.identityRequirementUnsatisfied) != true
            && flow.process.storedRequirement != .unsatisfied && flow.helper?.storedRequirement != .unsatisfied
    }
    /// The overlays a new admission applies after Block All, in the same order (own traffic, then Apple programs), so a re-decision
    /// of a waiting flow gives the verdict a fresh admission gives (BUG-SVC-02).
    private func overlayAllowance(_ decision: Decision, flow: Flow, identityChange: IdentityChange?) -> ServiceDecision? {
        ownAllowance(decision, flow: flow, identityChange: identityChange) ?? appleAllowance(decision, flow: flow, identityChange: identityChange)
    }

    public func outstandingPrompts(for principal: AgentPrincipal, now: Date? = nil) -> [Prompt] {
        expire(at: now ?? clock())
        refreshProcessLiveness(for: principal)
        return pending.values.compactMap { id in
            guard case .pending(var prompt) = records[id]?.evaluation, prompt.principal == principal else { return nil }
            prompt.processEnded = endedProcessPrompts.contains(prompt.token)
            return prompt
        }.sorted { $0.token.uuidString < $1.token.uuidString }
    }
    /// How many prompts wait for this user.
    public func pendingPromptCount(for principal: AgentPrincipal) -> Int {
        pending.values.reduce(0) { count, id in
            if case .pending(let prompt) = records[id]?.evaluation, prompt.principal == principal { return count + 1 }
            return count
        }
    }

    // MARK: ended processes

    /// Asks the liveness checker about every waiting prompt (of one user, or all) and remembers the ones whose process
    /// has ended. Returns the number newly found. Announces a prompt change when there is one. The ticker calls this
    /// without any RPC; the prompt list and the cancel calls call it too, so an answer is never older than the call.
    @discardableResult
    public func refreshProcessLiveness(for principal: AgentPrincipal? = nil) -> Int {
        var found = 0
        for (token, id) in pending where !endedProcessPrompts.contains(token) {
            guard case .pending(let prompt) = records[id]?.evaluation, principal == nil || prompt.principal == principal,
                let instance = prompt.flow.process.instanceID, liveness.isAlive(instanceID: instance) == false
            else { continue }
            endedProcessPrompts.insert(token)
            found += 1
        }
        if found > 0 { changes?.publish(.prompts) }
        return found
    }

    /// Cancels one waiting prompt whose process has ended (vendor action 3: "cancel", no verdict, no rule). With
    /// `includeOtherTerminatedOfSameExecutable` the user's other waiting prompts of the same executable whose process
    /// has also ended are cancelled too ("Cancel All"). A prompt of a process that still runs is refused:
    /// `ServiceError.processStillRunning`. The flow itself is finished with a deny, reason "Cancelled: the process
    /// ended", source `.cancelled`; nothing is stored and the monitor does not count it as a denied connection.
    public func cancelPrompt(token: UUID, principal: AgentPrincipal, includeOtherTerminatedOfSameExecutable: Bool = false, now: Date? = nil) throws -> [UUID] {
        guard !stopped else { throw ServiceError.stopped }
        let now = now ?? clock()
        expire(at: now)
        guard let id = pending[token], case .pending(let prompt) = records[id]?.evaluation else { throw ServiceError.stalePrompt }
        guard prompt.principal == principal else { throw ServiceError.unauthorized }
        refreshProcessLiveness(for: principal)
        guard endedProcessPrompts.contains(token) else { throw ServiceError.processStillRunning }
        var targets = [token]
        if includeOtherTerminatedOfSameExecutable {
            for (other, flowID) in pending where other != token && endedProcessPrompts.contains(other) {
                guard case .pending(let candidate) = records[flowID]?.evaluation, candidate.principal == principal,
                    candidate.flow.process.path == prompt.flow.process.path
                else { continue }
                targets.append(other)
            }
        }
        return cancel(targets.sorted { $0.uuidString < $1.uuidString }, now: now)
    }
    /// Cancels every waiting prompt of this user whose process has ended.
    public func cancelTerminatedPrompts(principal: AgentPrincipal, now: Date? = nil) throws -> [UUID] {
        guard !stopped else { throw ServiceError.stopped }
        let now = now ?? clock()
        expire(at: now)
        refreshProcessLiveness(for: principal)
        let targets = pending.compactMap { token, flowID -> UUID? in
            guard endedProcessPrompts.contains(token), case .pending(let prompt) = records[flowID]?.evaluation, prompt.principal == principal else {
                return nil
            }
            return token
        }.sorted { $0.uuidString < $1.uuidString }
        return cancel(targets, now: now)
    }
    private func cancel(_ tokens: [UUID], now: Date) -> [UUID] {
        tokens.filter { finish(token: $0, action: .deny, reason: "Cancelled: the process ended", source: .cancelled, now: now, ruleID: .set(nil)) != nil }
    }

    /// The pending prompt behind `token`, if it is still waiting and belongs to `principal`.
    public func pendingPrompt(token: UUID, principal: AgentPrincipal, now: Date? = nil) throws -> Prompt {
        guard !stopped else { throw ServiceError.stopped }
        expire(at: now ?? clock())
        guard let id = pending[token], case .pending(let prompt) = records[id]?.evaluation else { throw ServiceError.stalePrompt }
        guard prompt.principal == principal else { throw ServiceError.unauthorized }
        return prompt
    }

    /// `ruleID` replaces the attribution of the final decision, for a reply that created a rule. The original
    /// ask decision stays in `policyEvidence`.
    public func respond(token: UUID, action: Action, principal: AgentPrincipal, ruleID: String? = nil, now: Date? = nil) throws -> ServiceDecision {
        guard !stopped else { throw ServiceError.stopped }
        guard action != .ask else { throw ServiceError.invalidResponse }
        let now = now ?? clock()
        expire(at: now)
        guard let id = pending[token], case .pending(let prompt) = records[id]?.evaluation else { throw ServiceError.stalePrompt }
        guard prompt.principal == principal else { throw ServiceError.unauthorized }
        if prompt.identityChange != nil, action == .allow { throw ServiceError.identityChangePending }
        guard
            let result = finish(
                token: token, action: action, reason: ruleID == nil ? "Authenticated user response" : "Authenticated user response with new rule",
                source: .userResponse, now: now, ruleID: ruleID.map { .set($0) } ?? .keep)
        else { throw ServiceError.stalePrompt }
        return result
    }

    /// After the identity guard accepted a modification or disabled the check for this prompt's flow: evaluates the flow again with
    /// the changed processes' requirement states set to satisfied (or removed). A flow the normal policy decides is finished with
    /// that decision; one that still asks stays pending with the same token and deadline, now without `identityChange`.
    public func resolveIdentityPrompt(token: UUID, principal: AgentPrincipal, assessment: ApplicationIdentityGuard.Assessment, now: Date? = nil) throws
        -> Evaluation
    {
        guard !stopped else { throw ServiceError.stopped }
        let now = now ?? clock()
        expire(at: now)
        guard let id = pending[token], case .pending(let prompt) = records[id]?.evaluation else { throw ServiceError.stalePrompt }
        guard prompt.principal == principal else { throw ServiceError.unauthorized }
        guard prompt.identityChange != nil else { throw ServiceError.invalidResponse }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .millisecondsSince1970
        var flow = prompt.flow
        flow.process.storedRequirement = assessment.process
        if flow.helper != nil { flow.helper?.storedRequirement = assessment.helper }
        let decision = engine.evaluate(flow)
        if let allowed = overlayAllowance(decision, flow: flow, identityChange: nil) {
            guard
                let result = finish(
                    token: token, action: .allow, reason: allowed.reason, source: .policyChanged, now: now, ruleID: .set(nil),
                    hideFromMonitor: allowed.hideFromMonitor, evidence: decision)
            else { throw ServiceError.stalePrompt }
            records[id]?.fingerprint = try encoder.encode(flow)
            return .decided(result)
        }
        if decision.action != .ask {
            guard
                let result = finish(
                    token: token, action: decision.action, reason: "Application change resolved: " + decision.reason, source: .policyChanged, now: now,
                    ruleID: .set(decision.ruleID), hideFromMonitor: decision.hideFromMonitor, evidence: decision)
            else { throw ServiceError.stalePrompt }
            // The flow now carries the resolved requirement state; a repeated admission by the provider presents that state.
            records[id]?.fingerprint = try encoder.encode(flow)
            return .decided(result)
        }
        let replaced = Prompt(
            token: prompt.token, flow: flow, principal: prompt.principal, ruleID: decision.ruleID, hideFromMonitor: decision.hideFromMonitor,
            policyEvidence: decision, processEnded: prompt.processEnded, identityChange: nil, ancestry: prompt.ancestry)
        records[id] = Record(fingerprint: try encoder.encode(flow), evaluation: .pending(replaced))
        changes?.publish(.prompts)
        return .pending(replaced)
    }

    /// Denies every prompt whose deadline has passed. A platform scheduler (`ServiceTicker`) calls this even when
    /// no RPC arrives; getters and evaluation call it too.
    public func expire(at now: Date) {
        let expired = deadlines.filter { $0.value <= now }.map(\.key)
        for token in expired { _ = finish(token: token, action: .deny, reason: "Prompt deadline expired", source: .promptExpired, now: now) }
    }
    /// Earliest outstanding prompt deadline, for schedulers that sleep until the next expiry.
    public func nextDeadline() -> Date? { deadlines.values.min() }
    public var pendingCount: Int { pending.count }

    public func decision(for flowID: String, now: Date? = nil) -> ServiceDecision? {
        expire(at: now ?? clock())
        guard case .decided(let result) = records[flowID]?.evaluation else { return nil }
        return result
    }

    /// Called by trusted flow-close lifecycle only. Do not expose arbitrary retirement to UI clients.
    public func retire(flowID: String) {
        providerOwners.removeValue(forKey: flowID)
        if case .pending(let prompt) = records[flowID]?.evaluation {
            pending.removeValue(forKey: prompt.token)
            deadlines.removeValue(forKey: prompt.token)
            endedProcessPrompts.remove(prompt.token)
            changes?.publish(.prompts)
        }
        records.removeValue(forKey: flowID)
        if let identityGuard { Task { await identityGuard.forget(flowID: flowID) } }
    }

    public func replacePolicy(_ policy: Policy, pending behavior: PendingPolicyChange = .deny) throws {
        guard !stopped else { throw ServiceError.stopped }
        var replacement = try PolicyEngine(policy: policy, options: Self.engineOptions(guarded: identityGuard != nil))
        let now = clock()
        switch behavior {
        case .deny:
            for token in Array(pending.keys) {
                _ = finish(token: token, action: .deny, reason: "Policy changed while awaiting response", source: .policyChanged, now: now)
            }
        case .reevaluate:
            for token in pending.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
                guard let id = pending[token], case .pending(let prompt) = records[id]?.evaluation else { continue }
                let decision = replacement.evaluate(prompt.flow)
                if let allowed = overlayAllowance(decision, flow: prompt.flow, identityChange: prompt.identityChange) {
                    _ = finish(
                        token: token, action: .allow, reason: allowed.reason, source: .policyChanged, now: now, ruleID: .set(nil),
                        hideFromMonitor: allowed.hideFromMonitor, evidence: decision)
                    continue
                }
                guard decision.action != .ask else { continue }
                _ = finish(
                    token: token, action: decision.action, reason: "Policy changed: " + decision.reason, source: .policyChanged, now: now,
                    ruleID: .set(decision.ruleID), hideFromMonitor: decision.hideFromMonitor, evidence: decision)
            }
        }
        // Existing flow verdicts remain historical facts. Only newly admitted flows use new policy.
        engine = replacement
        dnsBlocker = DNSBlockMatcher(engine: replacement)
        Log.notice(.policy, "Policy replaced (\(policy.rules.count) rules)")
    }

    public func stop() {
        Log.notice(.policy, "Policy service stopping with \(pending.count) prompt(s) waiting")
        let now = clock()
        for token in Array(pending.keys) { _ = finish(token: token, action: .deny, reason: "Policy service stopped", source: .serviceStopped, now: now) }
        stopped = true
    }

    private func finish(
        token: UUID, action: Action, reason: String, source: DecisionSource, now: Date, ruleID: RuleAttribution = .keep,
        hideFromMonitor: Bool? = nil, evidence: Decision? = nil
    ) -> ServiceDecision? {
        guard let id = pending.removeValue(forKey: token), var record = records[id], case .pending(let prompt) = record.evaluation else { return nil }
        deadlines.removeValue(forKey: token)
        endedProcessPrompts.remove(token)
        let result = ServiceDecision(
            flowID: id, action: action,
            ruleID: {
                if case .set(let value) = ruleID { return value }
                return prompt.ruleID
            }(), reason: reason,
            hideFromMonitor: hideFromMonitor ?? prompt.hideFromMonitor, policyEvidence: evidence ?? prompt.policyEvidence)
        record.evaluation = .decided(result)
        records[id] = record
        observer?.decisionMade(DecisionEvent(flow: prompt.flow, decision: result, source: source, at: now))
        Log.info(.prompts, "Prompt finished: \(source.rawValue) \(action.rawValue)", detail: "\(prompt.flow.process.path) -> \(prompt.flow.remoteAddress)")
        changes?.publish(.prompts)
        return result
    }
}
