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
        let maximumPendingPerProgram: Int
        let askDuration: TimeInterval
    }
    /// Built anew at every policy change (profile switch, rule edit, subscription update), with what blocks names at the lookup.
    var engines: PolicyEngines
    private(set) var dnsBlockingRevision = UUID()
    /// The questions people hold during a Focus.
    var held = HeldQuestions()
    /// What the DNS proxy told about names that point to others, for `explain`.
    private(set) var observedAliases = ObservedAliases()
    private var seen = SeenProgramTable()
    private var ledger = FlowLedger()
    private var endings = FlowEndings()
    private var waits = DecisionWaits()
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
    ///   - maximumPending: connections that may wait for an answer at a time; past it one that asks is denied.
    ///   - maximumPendingPerProgram: the same for one program of one user, so that a program that keeps trying leaves room for the others.
    ///   - clock: the service's trusted time. Prompt deadlines, rule lifetimes and decision times come from here.
    ///   - liveness, appleVerifier, ancestry: the defaults are the live adapters, for the client packages' tests that build a
    ///     coordinator in process. The daemon passes every one of them, built on its own clock and code-signing adapter.
    public init(
        policy: Policy, maximumFlows: Int = 10_000, maximumPending: Int = 256, maximumPendingPerProgram: Int = 64, askDuration: TimeInterval = 30,
        clock: any WallClock = SystemClock(), observer: (any DecisionObserver)? = nil,
        liveness: any ProcessLivenessChecking = AuditTokenLiveness(codeSigning: SecurityCodeSigning.shared), changes: ServiceChangeHub? = nil,
        identityGuard: ApplicationIdentityGuard? = nil,
        appleVerifier: any ApplePlatformVerifying = AuditTokenAppleVerifier(checker: CodeSignatureChecker(), clock: SystemClock()),
        ancestry: any ProcessAncestryProviding = KernelProcessAncestry(liveness: AuditTokenLiveness(codeSigning: SecurityCodeSigning.shared)),
        blockAllExemptions: BlockAllExemptions = BlockAllExemptions()
    ) throws {
        guard maximumFlows > 0, maximumPending > 0, maximumPending <= maximumFlows, maximumPendingPerProgram > 0,
            askDuration.isFinite, askDuration > 0
        else { throw PolicyError.invalid("Invalid service limits") }
        engines = PolicyEngines(try PolicyEngine(policy: policy, options: Self.engineOptions(guarded: identityGuard != nil)))
        self.identityGuard = identityGuard
        limits = Limits(
            maximumFlows: maximumFlows, maximumPending: maximumPending, maximumPendingPerProgram: maximumPendingPerProgram, askDuration: askDuration)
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
    /// For what must last its time also when the clock is set meanwhile, and no longer because the Mac sleeps.
    nonisolated var currentElapsed: TimeInterval { clock.elapsed() }

    // MARK: admission

    /// - Parameter running: the flow is under way already, so it is decided without asking anyone. nil for a new flow.
    public func evaluate(
        _ admitted: Flow, principal: AgentPrincipal, identityChange: IdentityChange? = nil, running: RunningFlow? = nil
    ) throws -> Evaluation {
        let flow = verdicts.withoutQueriedName(admitted)
        let now = clock.now()
        guard !stopped else { throw ServiceError.stopped }
        guard principal.userID == flow.userID, flow.loginSessionID == principal.sessionID else { throw ServiceError.unauthorized }
        expire(at: now)
        if let existing = ledger.records[flow.id] {
            guard FlowLedger.isSameAdmission(existing.flow, flow) else { throw ServiceError.flowIdentityConflict }
            return existing.evaluation
        }
        guard ledger.records.count < limits.maximumFlows else { throw ServiceError.promptLimit }
        seen.note(flow)
        if let running {
            let decided = verdicts.verdict(forRunning: flow, running, identityChange: identityChange) { engines.evaluate(flow) }
            return .decided(record(decided, of: flow, at: now, isKnown: running == .allowed))
        }
        let waiting = ledger.waitingFlows(like: flow)
        let isFull = waiting.all >= limits.maximumPending || waiting.ofProgram >= limits.maximumPendingPerProgram
        let holder = held.holder(of: flow)
        let occasion = ConnectionVerdictPipeline.Occasion.admission(pendingFull: isFull, held: holder != nil)
        switch verdicts.verdict(for: flow, identityChange: identityChange, occasion: occasion, policy: { engines.evaluate(flow) }) {
        case .decided(let decided, let stage):
            stage.log(decided, flow: flow)
            // An application change is settled on its own flow, which is refused now, so there is nothing to review later.
            if stage == .questionHeld, let holder, identityChange == nil, let evidence = decided.policyEvidence {
                hold(flow, principal: principal, evidence: evidence, for: holder)
            }
            return .decided(record(decided, of: flow, at: now))
        case .ask(let decision):
            return .pending(ask(flow, principal: principal, evidence: decision, identityChange: identityChange, at: now))
        }
    }

    /// Collects the question `flow` would have asked. One that is on screen already is not asked twice.
    private func hold(_ flow: Flow, principal: AgentPrincipal, evidence: Decision, for holder: UInt32) {
        guard ledger.token(asking: FlowLedger.Question(flow: flow, evidence: evidence)) == nil else { return }
        let question = FlowLedger.Question(flow: flow, evidence: evidence, anyRun: true)
        guard !held.isRepeated(question, for: holder) else { return }
        let prompt = Prompt(
            token: UUID(), flow: flow, principal: principal, ruleID: evidence.ruleID, hideFromMonitor: evidence.hideFromMonitor, policyEvidence: evidence,
            ancestry: ancestryProvider.ancestors(ofInstanceID: (flow.helper ?? flow.process).instanceID ?? ""))
        held.hold(prompt, question: question, for: holder)
    }

    private func record(_ decision: ServiceDecision, of flow: Flow, at now: Date, isKnown: Bool = false) -> ServiceDecision {
        ledger.admit(flow, decision: decision)
        observer?.decisionMade(DecisionEvent(flow: flow, decision: decision, source: .policy, at: now, isKnown: isKnown))
        return decision
    }

    /// Lets `flow` wait for an answer: behind the prompt that already asks the same question, else with a prompt of its own. An application
    /// change is resolved flow by flow, so such a prompt stands for one flow.
    private func ask(_ flow: Flow, principal: AgentPrincipal, evidence: Decision, identityChange: IdentityChange?, at now: Date) -> Prompt {
        let question = identityChange == nil ? FlowLedger.Question(flow: flow, evidence: evidence) : nil
        let asked = question.flatMap(ledger.token(asking:))
        let prompt = Prompt(
            token: asked ?? UUID(), flow: flow, principal: principal, ruleID: evidence.ruleID, hideFromMonitor: evidence.hideFromMonitor,
            policyEvidence: evidence, identityChange: identityChange,
            ancestry: asked.flatMap(ledger.waitingPrompt)?.ancestry
                ?? ancestryProvider.ancestors(ofInstanceID: (flow.helper ?? flow.process).instanceID ?? ""))
        ledger.admit(flow, asking: prompt, question: question, deadline: now.addingTimeInterval(limits.askDuration))
        changes?.publish(.prompts)
        if asked == nil { Log.info(.prompts, "Prompt created", detail: "\(flow.process.path) -> \(flow.remoteAddress)") }
        return prompt
    }

    /// Whether the DNS proxy may answer `name` itself for this process (see `DNSBlockMatcher`), or with `aliases`, whether one of the names
    /// it points to is blocked. Uses the policy in force now, and remembers the aliases for `explain`.
    public func dnsBlockDecision(
        name: String, aliases: [String]?, process: ProcessIdentity?, userID: UInt32?, loginSessionID: String?, bootID: String?
    ) -> DNSBlockDecision? {
        let now = clock.now()
        if let aliases, let userID { observedAliases.record(aliases, of: name, userID: userID, at: now) }
        return engines.compiled(for: userID).dnsBlocker.decision(
            name: name, aliases: aliases, process: process, userID: userID, now: now, bootID: bootID, loginSessionID: loginSessionID)
    }

    /// Asks a copy of the engine about the connection that would have followed, so that nothing counts as used.
    func hidesLookup(of name: String, by identity: DNSQueryIdentity, bootID: String?) -> Bool {
        var flow = Flow(
            id: "lookup", process: identity.process, userID: identity.userID, direction: .outgoing, transport: .tcp, remoteAddress: "0.0.0.0", remotePort: 443,
            verifiedHostnames: [name], timestamp: clock.now())
        flow.loginSessionID = identity.loginSessionID
        flow.bootID = bootID
        var engine = engines.compiled(for: identity.userID).engine
        return engine.evaluate(flow).hideFromMonitor
    }

    /// After the history was erased: `explain` no longer tells which names were looked up, and nothing which programs connected.
    func forgetWhatWasSeen() { (observedAliases, seen) = (ObservedAliases(), SeenProgramTable()) }
    var seenRevision: UUID { seen.revision }
    func seenPrograms(_ query: SeenProgramsQuery, for viewer: UInt32, systemAccounts: Bool) -> SeenProgramsReply {
        seen.answer(query, for: viewer, systemAccounts: systemAccounts)
    }

    // MARK: provider leases

    /// Atomically binds a flow to one authenticated provider connection generation.
    public func evaluateProvider(
        _ flow: Flow, principal: AgentPrincipal, owner: UUID, identityChange: IdentityChange? = nil, running: RunningFlow? = nil
    ) throws -> Evaluation {
        guard ledger.mayLease(flow.id, to: owner) else { throw ServiceError.flowIdentityConflict }
        let result = try evaluate(flow, principal: principal, identityChange: identityChange, running: running)
        ledger.lease(flow.id, to: owner)
        return result
    }
    public func providerDecision(for flowID: String, owner: UUID) throws -> ServiceDecision? {
        guard ledger.isLeased(flowID, to: owner) else { throw ServiceError.unauthorized }
        return decision(for: flowID)
    }
    /// The same, as soon as there is a decision. nil when the flow is retired, the provider connection closes or it asks again.
    /// - Parameter isOpen: whether that connection is still open. It turns false before `forgetCalls` is called, so no call is left waiting.
    func nextProviderDecision(for flowID: String, owner: UUID, isOpen: @Sendable () -> Bool) async throws -> ServiceDecision? {
        if let decided = try providerDecision(for: flowID, owner: owner) { return decided }
        return await withCheckedContinuation { call in
            if isOpen() { waits.add(call, flowID: flowID, owner: owner) } else { call.resume(returning: nil) }
        }
    }
    /// The flow-close lifecycle of the provider connection that owns the flow; the only way a flow is retired.
    @discardableResult public func retireProvider(flowID: String, owner: UUID) -> Bool {
        guard ledger.isLeased(flowID, to: owner) else { return false }
        if ledger.retire(flowID) { changes?.publish(.prompts) }
        waits.end(flowID: flowID, with: nil)
        if let identityGuard { Task { await identityGuard.forget(flowID: flowID) } }
        return true
    }

    /// Lets go of allowed flows whose process is gone and that never reported (`TrafficStatsHub.closeEndedConnections`). The filter asks again
    /// about one that is open after all.
    public func forgetEnded(_ flowIDs: [String]) async {
        let ended = flowIDs.filter { ledger.decision(for: $0)?.action == .allow }
        for flowID in ended { _ = ledger.retire(flowID) }
        for flowID in ended { await identityGuard?.forget(flowID: flowID) }
    }

    // MARK: running connections

    /// The connections of `owner` that must end, as soon as there are any. Empty when the provider connection closes or asks again.
    /// - Parameter isOpen: whether that connection is still open. It turns false before `forgetCalls` is called, so no call is left waiting.
    func flowsToEnd(owner: UUID, isOpen: @Sendable () -> Bool) async -> [String] {
        await withCheckedContinuation { call in
            if isOpen() { endings.answer(call, for: owner) } else { call.resume(returning: []) }
        }
    }
    /// The provider connection closes: its open `flowsToEnd` and `nextProviderDecision` calls end.
    func forgetCalls(owner: UUID) {
        endings.forget(owner)
        waits.forget(owner)
    }

    /// Ends the allowed connections that the switches and the policy in force forbid. They are judged at `now`, so a rule that expired
    /// since the connection opened no longer counts.
    private func endForbiddenConnections(at now: Date) {
        let pipeline = verdicts
        let ending = ledger.endRunning { admitted in
            var flow = admitted
            flow.timestamp = now
            return pipeline.forbidsRunning(flow) { engines.evaluate(flow) }
        }
        guard !ending.isEmpty else { return }
        for (owner, flowIDs) in ending { endings.add(flowIDs, for: owner) }
        Log.notice(.policy, "Ending \(ending.values.joined().count) running connection(s) that are blocked now")
    }

    // MARK: LuLu-style switches

    /// The enforced settings. Applies at once: with block-everything on, waiting prompts that are not exempt are denied; with the
    /// filter off they are allowed; with Apple programs
    /// allowed, waiting prompts of Apple programs that no rule matched are allowed. Running connections the switches forbid end; the
    /// decisions already made stay as they were.
    public func setControls(_ new: TrafficControls) {
        guard new != verdicts.controls else { return }
        verdicts.controls = new
        guard !stopped else { return }
        let now = clock.now()
        let pipeline = verdicts
        for prompt in ledger.tokens.flatMap(ledger.waitingFlows(for:)) {
            // Every prompt the coordinator raises carries the engine's answer as its evidence.
            guard let evidence = prompt.policyEvidence else { continue }
            let verdict = pipeline.verdict(for: prompt.flow, identityChange: prompt.identityChange, occasion: .controlsChanged) { evidence }
            if case .decided(let decided, _) = verdict { _ = finish(flow: prompt.flow, source: .policyChanged, now: now) { _ in decided } }
        }
        endForbiddenConnections(at: now)
        endings.wake()
        Log.notice(
            .policy,
            "Traffic controls: filter \(new.filterEnabled ? "on" : "off"), allow Apple programs \(new.allowApplePrograms ? "on" : "off"), "
                + "block all traffic \(new.blockAllTraffic ? "on" : "off")")
    }
    public func currentControls() -> TrafficControls { verdicts.controls }
    /// Has the filter ask what holds while the service is away, for a setting that changes no verdict here.
    func callFilter() { endings.wake() }

    // MARK: prompts

    /// The prompts `principal` may answer (`PromptAudience`). `administrator` says that the caller may write the configuration; the same holds
    /// for every call below.
    public func outstandingPrompts(for principal: AgentPrincipal, administrator: Bool = false) -> [Prompt] {
        let audience = PromptAudience(userID: principal.userID, isAdministrator: administrator)
        expire(at: clock.now())
        noteEndedProcesses(for: audience)
        return ledger.prompts(for: audience).sorted { $0.token.uuidString < $1.token.uuidString }
    }
    /// How many prompts wait for this user.
    public func pendingPromptCount(for principal: AgentPrincipal, administrator: Bool = false) -> Int {
        ledger.prompts(for: PromptAudience(userID: principal.userID, isAdministrator: administrator)).count
    }

    /// Asks the liveness checker about every waiting prompt and remembers the ones whose process
    /// has ended. Returns the number newly found. Announces a prompt change when there is one. The ticker calls this
    /// without any RPC; the prompt list and the cancel calls call it too, so an answer is never older than the call.
    @discardableResult
    public func refreshProcessLiveness() -> Int { noteEndedProcesses(for: nil) }
    @discardableResult
    private func noteEndedProcesses(for audience: PromptAudience?) -> Int {
        let found = ledger.noteEndedProcesses(for: audience) { liveness.isAlive(instanceID: $0) }
        if found > 0 { changes?.publish(.prompts) }
        return found
    }

    /// Cancels one waiting prompt whose process has ended (vendor action 3: "cancel", no verdict, no rule). With
    /// `includeOtherTerminatedOfSameExecutable` the user's other waiting prompts of the same executable whose process
    /// has also ended are cancelled too ("Cancel All"). A prompt of a process that still runs is refused:
    /// `ServiceError.processStillRunning`. The flow itself is finished with a deny, reason "Cancelled: the process
    /// ended", source `.cancelled`; nothing is stored and the monitor does not count it as a denied connection.
    public func cancelPrompt(
        token: UUID, principal: AgentPrincipal, administrator: Bool = false, includeOtherTerminatedOfSameExecutable: Bool = false
    ) throws -> [UUID] {
        let audience = PromptAudience(userID: principal.userID, isAdministrator: administrator)
        let now = clock.now()
        let prompt = try waitingPrompt(token, for: audience, at: now)
        noteEndedProcesses(for: audience)
        guard ledger.hasEnded(token) else { throw ServiceError.processStillRunning }
        var targets = [token]
        if includeOtherTerminatedOfSameExecutable {
            targets += ledger.endedPrompts(for: audience).filter { $0.token != token && $0.flow.process.path == prompt.flow.process.path }.map(\.token)
        }
        return cancel(targets.sorted { $0.uuidString < $1.uuidString }, now: now)
    }
    /// Cancels every waiting prompt of this user whose process has ended.
    public func cancelTerminatedPrompts(principal: AgentPrincipal, administrator: Bool = false) throws -> [UUID] {
        let audience = PromptAudience(userID: principal.userID, isAdministrator: administrator)
        guard !stopped else { throw ServiceError.stopped }
        let now = clock.now()
        expire(at: now)
        noteEndedProcesses(for: audience)
        return cancel(ledger.endedPrompts(for: audience).map(\.token).sorted { $0.uuidString < $1.uuidString }, now: now)
    }
    private func cancel(_ tokens: [UUID], now: Date) -> [UUID] {
        let pipeline = verdicts
        return tokens.filter { finish(token: $0, source: .cancelled, now: now) { pipeline.ending($0, .cancelled) } != nil }
    }

    /// The pending prompt behind `token`, if it is still waiting and `principal` may answer it.
    public func pendingPrompt(token: UUID, principal: AgentPrincipal, administrator: Bool = false) throws -> Prompt {
        try waitingPrompt(token, for: PromptAudience(userID: principal.userID, isAdministrator: administrator), at: clock.now())
    }

    /// `ruleID` replaces the attribution of the final decision, for a reply that created a rule. The original
    /// ask decision stays in `policyEvidence`.
    /// The answer decides every connection that waits for this prompt. A rule may name the address or the protocol shown, so with one the
    /// connections to other addresses of the server or over the other protocol keep waiting; the new policy decides about them next.
    public func respond(
        token: UUID, action: Action, principal: AgentPrincipal, administrator: Bool = false, ruleID: String? = nil
    ) throws -> ServiceDecision {
        guard !stopped else { throw ServiceError.stopped }
        guard action != .ask else { throw ServiceError.invalidResponse }
        let now = clock.now()
        let prompt = try waitingPrompt(token, for: PromptAudience(userID: principal.userID, isAdministrator: administrator), at: now)
        if prompt.identityChange != nil, action == .allow { throw ServiceError.identityChangePending }
        let pipeline = verdicts
        let answered = { (other: Prompt) in ruleID == nil || other.flow.hasTarget(of: prompt.flow) }
        guard let result = finish(token: token, source: .userResponse, now: now, where: answered, { pipeline.ending($0, .answered(action, ruleID: ruleID)) })
        else { throw ServiceError.stalePrompt }
        return result
    }

    /// After the identity guard accepted a modification or disabled the check for this prompt's flow: evaluates the flow again with
    /// the changed processes' requirement states set to satisfied (or removed). A flow the normal policy decides is finished with
    /// that decision; one that still asks stays pending with the same token and deadline, now without `identityChange`.
    public func resolveIdentityPrompt(
        token: UUID, principal: AgentPrincipal, administrator: Bool = false, assessment: ApplicationIdentityGuard.Assessment
    ) throws -> Evaluation {
        let now = clock.now()
        let prompt = try waitingPrompt(token, for: PromptAudience(userID: principal.userID, isAdministrator: administrator), at: now)
        guard prompt.identityChange != nil else { throw ServiceError.invalidResponse }
        return try resolve(prompt, assessment: assessment, at: now)
    }
    /// The waiting prompts about a changed program, whoever may answer them: which program is trusted holds for the whole Mac.
    func identityPrompts() -> [Prompt] { ledger.tokens.compactMap(ledger.waitingPrompt).filter { $0.identityChange != nil } }
    /// The same for a prompt that the answer to another one settled. Nothing happens when it ended meanwhile.
    func settleIdentityPrompt(token: UUID, assessment: ApplicationIdentityGuard.Assessment) {
        let now = clock.now()
        expire(at: now)
        guard let prompt = ledger.waitingPrompt(token), prompt.identityChange != nil else { return }
        _ = try? resolve(prompt, assessment: assessment, at: now)
    }
    private func resolve(_ prompt: Prompt, assessment: ApplicationIdentityGuard.Assessment, at now: Date) throws -> Evaluation {
        var flow = prompt.flow
        flow.process.storedRequirement = assessment.process
        if flow.helper != nil { flow.helper?.storedRequirement = assessment.helper }
        switch verdicts.verdict(for: flow, identityChange: nil, occasion: .identityResolved, policy: { engines.evaluate(flow) }) {
        case .decided(let decided, _):
            guard let result = finish(token: prompt.token, source: .policyChanged, now: now, { _ in decided }) else { throw ServiceError.stalePrompt }
            // The flow now carries the resolved requirement state; a repeated admission by the provider presents that state.
            ledger.setFlow(flow)
            return .decided(result)
        case .ask(let decision):
            let replaced = Prompt(
                token: prompt.token, flow: flow, principal: prompt.principal, ruleID: decision.ruleID, hideFromMonitor: decision.hideFromMonitor,
                policyEvidence: decision, processEnded: prompt.processEnded, identityChange: nil, ancestry: prompt.ancestry)
            ledger.replace(flow.id, with: FlowLedger.Record(flow: flow, evaluation: .pending(replaced)))
            changes?.publish(.prompts)
            return .pending(replaced)
        }
    }

    /// The waiting prompt behind `token` for a caller's call: the service runs, prompts expired at `now` are gone first, and the
    /// prompt is one `audience` may answer.
    private func waitingPrompt(_ token: UUID, for audience: PromptAudience, at now: Date) throws -> Prompt {
        guard !stopped else { throw ServiceError.stopped }
        expire(at: now)
        guard let prompt = ledger.waitingPrompt(token) else { throw ServiceError.stalePrompt }
        guard audience.includes(prompt) else { throw ServiceError.unauthorized }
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
    public var pendingCount: Int { ledger.promptCount }

    public func decision(for flowID: String) -> ServiceDecision? {
        expire(at: clock.now())
        return ledger.decision(for: flowID)
    }

    // MARK: policy swap and stop

    public func replacePolicy(_ policy: Policy, pending behavior: PendingPolicyChange = .deny) throws {
        try replacePolicy(PolicyValidator.validate(policy, options: engineOptions), pending: behavior)
    }

    /// The same for a policy already compiled with `engineOptions`. `personal` is given while not everybody has the same profile.
    func replacePolicy(_ policy: CompiledPolicy, pending behavior: PendingPolicyChange, personal: PersonalPolicies? = nil) throws {
        guard !stopped else { throw ServiceError.stopped }
        var replacement = PolicyEngines(PolicyEngine(compiled: policy), personal: personal)
        let now = clock.now()
        let pipeline = verdicts
        switch behavior {
        case .deny:
            for token in ledger.tokens {
                _ = finish(token: token, source: .policyChanged, now: now) { pipeline.ending($0, .policyReplaced) }
            }
        case .reevaluate:
            for prompt in ledger.tokens.flatMap(ledger.waitingFlows(for:)) {
                let verdict = pipeline.verdict(for: prompt.flow, identityChange: prompt.identityChange, occasion: .policyChanged) {
                    replacement.evaluate(prompt.flow)
                }
                switch verdict {
                case .decided(let decided, _): _ = finish(flow: prompt.flow, source: .policyChanged, now: now) { _ in decided }
                case .ask(let evidence): if ledger.reconsider(prompt.flow.id, evidence: evidence) { changes?.publish(.prompts) }
                }
            }
        }
        // Existing flow verdicts remain historical facts; a running connection the new policy denies ends.
        engines = replacement
        dnsBlockingRevision = UUID()
        endForbiddenConnections(at: now)
        endings.wake()
        Log.notice(.policy, "Policy replaced (\(policy.policy.rules.count) rules)")
    }

    public func stop() {
        Log.notice(.policy, "Policy service stopping with \(ledger.promptCount) prompt(s) waiting")
        let now = clock.now()
        let pipeline = verdicts
        for token in ledger.tokens { _ = finish(token: token, source: .serviceStopped, now: now) { pipeline.ending($0, .serviceStopped) } }
        stopped = true
    }

    /// Ends a waiting prompt: every flow that waits for it (and that `isMeant` takes) gets the decision `decide` builds for it, always through
    /// `ConnectionVerdictPipeline`. Returns the decision of the flow the prompt showed.
    private func finish(
        token: UUID, source: DecisionSource, now: Date, where isMeant: (Prompt) -> Bool = { _ in true }, _ decide: (Prompt) -> ServiceDecision
    ) -> ServiceDecision? {
        var shown: ServiceDecision?
        for prompt in ledger.waitingFlows(for: token) where isMeant(prompt) {
            let result = finish(flow: prompt.flow, source: source, now: now, decide)
            if shown == nil { shown = result }
        }
        return shown
    }
    /// Ends the wait of one flow and announces its decision.
    private func finish(flow: Flow, source: DecisionSource, now: Date, _ decide: (Prompt) -> ServiceDecision) -> ServiceDecision? {
        guard let result = ledger.finish(flow: flow.id, decide) else { return nil }
        waits.end(flowID: flow.id, with: result)
        observer?.decisionMade(DecisionEvent(flow: flow, decision: result, source: source, at: now))
        Log.info(.prompts, "Prompt finished: \(source.rawValue) \(result.action.rawValue)", detail: "\(flow.process.path) -> \(flow.remoteAddress)")
        changes?.publish(.prompts)
        return result
    }
}

extension ConnectionVerdictPipeline.Stage {
    /// The log line of a decision made at admission. Block All decides without a rule and stores nothing as a rule.
    fileprivate func log(_ decided: ServiceDecision, flow: Flow) {
        let route = "\(flow.process.path) -> \(flow.remoteAddress):\(flow.servicePort.map(String.init) ?? "-")"
        switch self {
        case .blockAll: Log.debug(.policy, "Decision deny (Block All Traffic)", detail: route)
        case .filterOff: Log.debug(.policy, "Decision allow (filter off)", detail: route)
        case .ownTraffic: Log.debug(.policy, "Decision allow (own traffic)", detail: route)
        case .nameLookup: Log.debug(.policy, "Decision allow (name lookup)", detail: route)
        case .applePrograms: Log.debug(.policy, "Decision allow (Apple program)", detail: route)
        case .questionHeld: Log.info(.prompts, "Decision deny (question held during a Focus)", detail: route)
        case .pendingLimit: Log.info(.prompts, "Decision deny (pending prompt limit)", detail: route)
        case .policy: Log.debug(.policy, "Decision \(decided.action.rawValue)", detail: "\(route) rule \(decided.ruleID ?? "-")")
        }
    }
}
