import Clocks
import Foundation
import PolicyCore
import PolicyWire
import ProcessIdentityBoundary

/// Original service state machine. IPC authentication and OS identity resolution are platform duties.
/// Each flow is immutable after admission; an identifier cannot be reused to change identity/destination. The actor owns the
/// flows, the prompts and the provider leases (`FlowLedger`), runs every verdict through `ConnectionVerdictPipeline`, and
/// announces each final decision. Time is always the injected clock's.
public actor PolicyCoordinator {
    private struct Limits {
        let maximumFlows: Int
        let maximumPending: Int
        let askDuration: TimeInterval
    }
    private(set) var engine: PolicyEngine
    /// Rebuilt with the engine at every policy change (profile switch, rule edit, subscription update), so it always matches `engine`.
    private(set) var dnsBlocker: DNSBlockMatcher
    private var ledger = FlowLedger()
    private var stopped = false
    private let limits: Limits
    private let clock: any WallClock
    private let observer: (any DecisionObserver)?
    private let liveness: any ProcessLivenessChecking
    private let changes: ServiceChangeHub?
    /// Application change protection. nil switches it off (existing behaviour).
    public nonisolated let identityGuard: ApplicationIdentityGuard?
    private var profileProvider: (any ActiveProfileProviding)?
    /// The overlays over the switches in force now. The configuration service pushes the saved switches with `setControls`.
    private(set) var verdicts: ConnectionVerdictPipeline
    private let ancestryProvider: any ProcessAncestryProviding

    /// - Parameters:
    ///   - clock: the service's trusted time. Prompt deadlines, rule lifetimes and decision times come from here.
    ///   - liveness, appleVerifier, ancestry: the defaults are the live adapters, for the client packages' tests that build a
    ///     coordinator in process. The daemon passes every one of them, built on its own clock and code-signing adapter.
    public init(
        policy: Policy, maximumFlows: Int = 10_000, maximumPending: Int = 256, askDuration: TimeInterval = 30,
        clock: any WallClock = SystemClock(), observer: (any DecisionObserver)? = nil,
        liveness: any ProcessLivenessChecking = AuditTokenLiveness(codeSigning: SecurityCodeSigning.shared), changes: ServiceChangeHub? = nil,
        identityGuard: ApplicationIdentityGuard? = nil,
        appleVerifier: any ApplePlatformVerifying = AuditTokenAppleVerifier(checker: CodeSignatureChecker(), clock: SystemClock()),
        ancestry: any ProcessAncestryProviding = KernelProcessAncestry(liveness: AuditTokenLiveness(codeSigning: SecurityCodeSigning.shared)),
        blockAllExemptions: BlockAllExemptions = BlockAllExemptions()
    ) throws {
        guard maximumFlows > 0, maximumPending > 0, maximumPending <= maximumFlows,
            askDuration.isFinite, askDuration > 0
        else { throw PolicyError.invalid("Invalid service limits") }
        let built = try PolicyEngine(policy: policy, options: Self.engineOptions(guarded: identityGuard != nil))
        engine = built
        dnsBlocker = DNSBlockMatcher(engine: built)
        self.identityGuard = identityGuard
        limits = Limits(maximumFlows: maximumFlows, maximumPending: maximumPending, askDuration: askDuration)
        self.clock = clock
        self.observer = observer
        self.liveness = liveness
        self.changes = changes
        verdicts = ConnectionVerdictPipeline(controls: TrafficControls(), exemptions: blockAllExemptions, appleVerifier: appleVerifier)
        self.ancestryProvider = ancestry
    }

    private static func engineOptions(guarded: Bool) -> PolicyEngine.Options {
        var options = PolicyEngine.Options()
        // With a guard the adapter supplies stored-requirement states, so row 21 is modelled (default off in PolicyCore).
        options.alertOnUnsatisfiedStoredRequirement = guarded
        return options
    }
    nonisolated var engineOptions: PolicyEngine.Options { Self.engineOptions(guarded: identityGuard != nil) }
    /// The configuration service registers itself here so provider-role calls can read the active profile.
    public func setActiveProfileProvider(_ provider: (any ActiveProfileProviding)?) { profileProvider = provider }
    public func activeProfileProvider() -> (any ActiveProfileProviding)? { profileProvider }

    /// The service's trusted time. Every decision, deadline and expiry below is judged against it, never a caller's.
    public nonisolated var currentTime: Date { clock.now() }

    // MARK: admission

    public func evaluate(_ flow: Flow, principal: AgentPrincipal, identityChange: IdentityChange? = nil) throws -> Evaluation {
        let now = clock.now()
        guard !stopped else { throw ServiceError.stopped }
        guard principal.userID == flow.userID, flow.loginSessionID == principal.sessionID else { throw ServiceError.unauthorized }
        expire(at: now)
        let fingerprint = try FlowLedger.fingerprint(of: flow)
        if let existing = ledger.records[flow.id] {
            guard existing.fingerprint == fingerprint else { throw ServiceError.flowIdentityConflict }
            return existing.evaluation
        }
        guard ledger.records.count < limits.maximumFlows else { throw ServiceError.promptLimit }
        let evaluation: Evaluation
        let occasion = ConnectionVerdictPipeline.Occasion.admission(pendingFull: ledger.waiting.count >= limits.maximumPending)
        switch verdicts.verdict(for: flow, identityChange: identityChange, occasion: occasion, policy: { engine.evaluate(flow) }) {
        case .decided(let decided, let stage):
            evaluation = .decided(decided)
            observer?.decisionMade(DecisionEvent(flow: flow, decision: decided, source: .policy, at: now))
            stage.log(decided, flow: flow)
        case .ask(let decision):
            let prompt = Prompt(
                token: UUID(), flow: flow, principal: principal, ruleID: decision.ruleID, hideFromMonitor: decision.hideFromMonitor,
                policyEvidence: decision, identityChange: identityChange,
                ancestry: ancestryProvider.ancestors(ofInstanceID: (flow.helper ?? flow.process).instanceID ?? ""))
            evaluation = .pending(prompt)
            changes?.publish(.prompts)
            Log.info(.prompts, "Prompt created", detail: "\(flow.process.path) -> \(flow.remoteAddress)")
        }
        ledger.admit(flow.id, fingerprint: fingerprint, evaluation: evaluation, deadline: now.addingTimeInterval(limits.askDuration))
        return evaluation
    }

    /// Whether the DNS proxy may answer `name` itself for this process (see `DNSBlockMatcher`). Uses the policy in force now.
    public func dnsBlockDecision(name: String, process: ProcessIdentity?, userID: UInt32?, loginSessionID: String?, bootID: String?) -> DNSBlockDecision? {
        dnsBlocker.decision(name: name, process: process, userID: userID, now: clock.now(), bootID: bootID, loginSessionID: loginSessionID)
    }

    // MARK: provider leases

    /// Atomically binds a flow to one authenticated provider connection generation.
    public func evaluateProvider(_ flow: Flow, principal: AgentPrincipal, owner: UUID, identityChange: IdentityChange? = nil) throws -> Evaluation {
        guard ledger.mayLease(flow.id, to: owner) else { throw ServiceError.flowIdentityConflict }
        let result = try evaluate(flow, principal: principal, identityChange: identityChange)
        ledger.lease(flow.id, to: owner)
        return result
    }
    public func providerDecision(for flowID: String, owner: UUID) throws -> ServiceDecision? {
        guard ledger.isLeased(flowID, to: owner) else { throw ServiceError.unauthorized }
        return decision(for: flowID)
    }
    /// The flow-close lifecycle of the provider connection that owns the flow; the only way a flow is retired.
    @discardableResult public func retireProvider(flowID: String, owner: UUID) -> Bool {
        guard ledger.isLeased(flowID, to: owner) else { return false }
        if ledger.retire(flowID) { changes?.publish(.prompts) }
        if let identityGuard { Task { await identityGuard.forget(flowID: flowID) } }
        return true
    }

    // MARK: LuLu-style switches

    /// The enforced settings. Applies at once: with block-everything on, waiting prompts that are not exempt are denied; with the
    /// filter off they are allowed; with Apple programs
    /// allowed, waiting prompts of Apple programs that no rule matched are allowed. Decisions already made stay as they were.
    public func setControls(_ new: TrafficControls) {
        guard new != verdicts.controls else { return }
        verdicts.controls = new
        guard !stopped else { return }
        let now = clock.now()
        let pipeline = verdicts
        for token in ledger.waiting.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
            // Every prompt the coordinator raises carries the engine's answer as its evidence.
            guard let prompt = ledger.waitingPrompt(token)?.prompt, let evidence = prompt.policyEvidence else { continue }
            let verdict = pipeline.verdict(for: prompt.flow, identityChange: prompt.identityChange, occasion: .controlsChanged) { evidence }
            if case .decided(let decided, _) = verdict { _ = finish(token: token, source: .policyChanged, now: now) { _ in decided } }
        }
        Log.notice(
            .policy,
            "Traffic controls: filter \(new.filterEnabled ? "on" : "off"), allow Apple programs \(new.allowApplePrograms ? "on" : "off"), "
                + "block all traffic \(new.blockAllTraffic ? "on" : "off")")
    }
    public func currentControls() -> TrafficControls { verdicts.controls }

    // MARK: prompts

    public func outstandingPrompts(for principal: AgentPrincipal) -> [Prompt] {
        expire(at: clock.now())
        refreshProcessLiveness(for: principal)
        return ledger.prompts(of: principal).sorted { $0.token.uuidString < $1.token.uuidString }
    }
    /// How many prompts wait for this user.
    public func pendingPromptCount(for principal: AgentPrincipal) -> Int { ledger.prompts(of: principal).count }

    /// Asks the liveness checker about every waiting prompt (of one user, or all) and remembers the ones whose process
    /// has ended. Returns the number newly found. Announces a prompt change when there is one. The ticker calls this
    /// without any RPC; the prompt list and the cancel calls call it too, so an answer is never older than the call.
    @discardableResult
    public func refreshProcessLiveness(for principal: AgentPrincipal? = nil) -> Int {
        let found = ledger.noteEndedProcesses(of: principal) { liveness.isAlive(instanceID: $0) }
        if found > 0 { changes?.publish(.prompts) }
        return found
    }

    /// Cancels one waiting prompt whose process has ended (vendor action 3: "cancel", no verdict, no rule). With
    /// `includeOtherTerminatedOfSameExecutable` the user's other waiting prompts of the same executable whose process
    /// has also ended are cancelled too ("Cancel All"). A prompt of a process that still runs is refused:
    /// `ServiceError.processStillRunning`. The flow itself is finished with a deny, reason "Cancelled: the process
    /// ended", source `.cancelled`; nothing is stored and the monitor does not count it as a denied connection.
    public func cancelPrompt(token: UUID, principal: AgentPrincipal, includeOtherTerminatedOfSameExecutable: Bool = false) throws -> [UUID] {
        let now = clock.now()
        let prompt = try waitingPrompt(token, of: principal, at: now)
        refreshProcessLiveness(for: principal)
        guard ledger.hasEnded(token) else { throw ServiceError.processStillRunning }
        var targets = [token]
        if includeOtherTerminatedOfSameExecutable {
            targets += ledger.endedPrompts(of: principal).filter { $0.token != token && $0.flow.process.path == prompt.flow.process.path }.map(\.token)
        }
        return cancel(targets.sorted { $0.uuidString < $1.uuidString }, now: now)
    }
    /// Cancels every waiting prompt of this user whose process has ended.
    public func cancelTerminatedPrompts(principal: AgentPrincipal) throws -> [UUID] {
        guard !stopped else { throw ServiceError.stopped }
        let now = clock.now()
        expire(at: now)
        refreshProcessLiveness(for: principal)
        return cancel(ledger.endedPrompts(of: principal).map(\.token).sorted { $0.uuidString < $1.uuidString }, now: now)
    }
    private func cancel(_ tokens: [UUID], now: Date) -> [UUID] {
        let pipeline = verdicts
        return tokens.filter { finish(token: $0, source: .cancelled, now: now) { pipeline.ending($0, .cancelled) } != nil }
    }

    /// The pending prompt behind `token`, if it is still waiting and belongs to `principal`.
    public func pendingPrompt(token: UUID, principal: AgentPrincipal) throws -> Prompt { try waitingPrompt(token, of: principal, at: clock.now()) }

    /// `ruleID` replaces the attribution of the final decision, for a reply that created a rule. The original
    /// ask decision stays in `policyEvidence`.
    public func respond(token: UUID, action: Action, principal: AgentPrincipal, ruleID: String? = nil) throws -> ServiceDecision {
        guard !stopped else { throw ServiceError.stopped }
        guard action != .ask else { throw ServiceError.invalidResponse }
        let now = clock.now()
        let prompt = try waitingPrompt(token, of: principal, at: now)
        if prompt.identityChange != nil, action == .allow { throw ServiceError.identityChangePending }
        let pipeline = verdicts
        guard let result = finish(token: token, source: .userResponse, now: now, { pipeline.ending($0, .answered(action, ruleID: ruleID)) })
        else { throw ServiceError.stalePrompt }
        return result
    }

    /// After the identity guard accepted a modification or disabled the check for this prompt's flow: evaluates the flow again with
    /// the changed processes' requirement states set to satisfied (or removed). A flow the normal policy decides is finished with
    /// that decision; one that still asks stays pending with the same token and deadline, now without `identityChange`.
    public func resolveIdentityPrompt(token: UUID, principal: AgentPrincipal, assessment: ApplicationIdentityGuard.Assessment) throws -> Evaluation {
        let now = clock.now()
        let prompt = try waitingPrompt(token, of: principal, at: now)
        guard prompt.identityChange != nil else { throw ServiceError.invalidResponse }
        var flow = prompt.flow
        flow.process.storedRequirement = assessment.process
        if flow.helper != nil { flow.helper?.storedRequirement = assessment.helper }
        switch verdicts.verdict(for: flow, identityChange: nil, occasion: .identityResolved, policy: { engine.evaluate(flow) }) {
        case .decided(let decided, _):
            guard let result = finish(token: token, source: .policyChanged, now: now, { _ in decided }) else { throw ServiceError.stalePrompt }
            // The flow now carries the resolved requirement state; a repeated admission by the provider presents that state.
            ledger.setFingerprint(try FlowLedger.fingerprint(of: flow), of: flow.id)
            return .decided(result)
        case .ask(let decision):
            let replaced = Prompt(
                token: prompt.token, flow: flow, principal: prompt.principal, ruleID: decision.ruleID, hideFromMonitor: decision.hideFromMonitor,
                policyEvidence: decision, processEnded: prompt.processEnded, identityChange: nil, ancestry: prompt.ancestry)
            ledger.replace(flow.id, with: FlowLedger.Record(fingerprint: try FlowLedger.fingerprint(of: flow), evaluation: .pending(replaced)))
            changes?.publish(.prompts)
            return .pending(replaced)
        }
    }

    /// The waiting prompt behind `token` for a caller's call: the service runs, prompts expired at `now` are gone first, and the
    /// prompt belongs to `principal`.
    private func waitingPrompt(_ token: UUID, of principal: AgentPrincipal, at now: Date) throws -> Prompt {
        guard !stopped else { throw ServiceError.stopped }
        expire(at: now)
        guard let prompt = ledger.waitingPrompt(token)?.prompt else { throw ServiceError.stalePrompt }
        guard prompt.principal == principal else { throw ServiceError.unauthorized }
        return prompt
    }

    // MARK: expiry and decisions

    /// Denies every prompt whose deadline has passed. A platform scheduler (`ServiceTicker`) calls this even when
    /// no RPC arrives; getters and evaluation call it too.
    public func expire(at now: Date) {
        let pipeline = verdicts
        for token in ledger.expired(at: now) { _ = finish(token: token, source: .promptExpired, now: now) { pipeline.ending($0, .expired) } }
    }
    /// Earliest outstanding prompt deadline, for schedulers that sleep until the next expiry.
    public func nextDeadline() -> Date? { ledger.nextDeadline }
    public var pendingCount: Int { ledger.waiting.count }

    public func decision(for flowID: String) -> ServiceDecision? {
        expire(at: clock.now())
        return ledger.decision(for: flowID)
    }

    // MARK: policy swap and stop

    public func replacePolicy(_ policy: Policy, pending behavior: PendingPolicyChange = .deny) throws {
        try replacePolicy(PolicyValidator.validate(policy, options: engineOptions), pending: behavior)
    }

    /// The same for a policy already compiled with `engineOptions`.
    func replacePolicy(_ policy: CompiledPolicy, pending behavior: PendingPolicyChange) throws {
        guard !stopped else { throw ServiceError.stopped }
        var replacement = PolicyEngine(compiled: policy)
        let now = clock.now()
        let pipeline = verdicts
        switch behavior {
        case .deny:
            for token in Array(ledger.waiting.keys) {
                _ = finish(token: token, source: .policyChanged, now: now) { pipeline.ending($0, .policyReplaced) }
            }
        case .reevaluate:
            for token in ledger.waiting.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
                guard let prompt = ledger.waitingPrompt(token)?.prompt else { continue }
                let verdict = pipeline.verdict(for: prompt.flow, identityChange: prompt.identityChange, occasion: .policyChanged) {
                    replacement.evaluate(prompt.flow)
                }
                if case .decided(let decided, _) = verdict { _ = finish(token: token, source: .policyChanged, now: now) { _ in decided } }
            }
        }
        // Existing flow verdicts remain historical facts. Only newly admitted flows use new policy.
        engine = replacement
        dnsBlocker = DNSBlockMatcher(engine: replacement)
        Log.notice(.policy, "Policy replaced (\(policy.policy.rules.count) rules)")
    }

    public func stop() {
        Log.notice(.policy, "Policy service stopping with \(ledger.waiting.count) prompt(s) waiting")
        let now = clock.now()
        let pipeline = verdicts
        for token in Array(ledger.waiting.keys) { _ = finish(token: token, source: .serviceStopped, now: now) { pipeline.ending($0, .serviceStopped) } }
        stopped = true
    }

    /// Ends a waiting prompt with the decision `decide` builds from it (always through `ConnectionVerdictPipeline`) and announces it.
    private func finish(token: UUID, source: DecisionSource, now: Date, _ decide: (Prompt) -> ServiceDecision) -> ServiceDecision? {
        guard let (prompt, result) = ledger.finish(token, decide) else { return nil }
        observer?.decisionMade(DecisionEvent(flow: prompt.flow, decision: result, source: source, at: now))
        Log.info(
            .prompts, "Prompt finished: \(source.rawValue) \(result.action.rawValue)", detail: "\(prompt.flow.process.path) -> \(prompt.flow.remoteAddress)")
        changes?.publish(.prompts)
        return result
    }
}

extension ConnectionVerdictPipeline.Stage {
    /// The log line of a decision made at admission. Block All decides without a rule and stores nothing as a rule.
    fileprivate func log(_ decided: ServiceDecision, flow: Flow) {
        let route = "\(flow.process.path) -> \(flow.remoteAddress):\(flow.remotePort.map(String.init) ?? "-")"
        switch self {
        case .blockAll: Log.debug(.policy, "Decision deny (Block All Traffic)", detail: route)
        case .filterOff: Log.debug(.policy, "Decision allow (filter off)", detail: route)
        case .ownTraffic: Log.debug(.policy, "Decision allow (own traffic)", detail: route)
        case .applePrograms: Log.debug(.policy, "Decision allow (Apple program)", detail: route)
        case .pendingLimit: Log.info(.prompts, "Decision deny (pending prompt limit)", detail: route)
        case .policy: Log.debug(.policy, "Decision \(decided.action.rawValue)", detail: "\(route) rule \(decided.ruleID ?? "-")")
        }
    }
}
