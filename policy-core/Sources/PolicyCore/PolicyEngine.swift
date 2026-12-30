import Foundation

/// Original matcher using recovered comparator fields and the verified ordinary/blocklist gateway.
/// Rule matching and lifecycle remain independently implemented; unresolved orderings stay explicit.
/// Behaviour is labelled with the rows of `private research notes` in `policy-core/README.md`.
///
/// The engine assembles the decision from parts that each own one question (SRP-CORE-01): `PolicyValidator` (is the policy valid,
/// and its indexes), `RuleMatcher` (does a rule apply), `CandidateRanking` (which applicable rule is credited), `NameEvaluation`
/// (one name's result), `Verdict` (the names combined under the mode), `PresentationMatcher` (hide, notify, sound) and
/// `LifetimeLedger` (once-rules and lifetime events). `DNSBlockMatcher` is built from the same matcher and ranking.
public struct PolicyEngine {
    /// Choices for behaviour the evidence leaves open. Defaults are the documented best guesses.
    public struct Options: Sendable {
        /// Row 12, Medium: the name macOS reports for the connection (`Flow.assertedHostname`) is evaluated too, and only a deny is taken
        /// from it. It needs no DNS verification: a program that claims a denied name only blocks itself. The vendor also wants it to be a
        /// verified name; here that let a connection through whenever macOS answered the lookup from its cache.
        public var adoptAssertedNameOnlyToDeny = true
        /// Row 21, Medium (default off): when the adapter reports a stored code requirement for the app or helper that
        /// is not satisfied, Allow, Ask and no-match results go to the alert in every mode (including Silent Allow).
        /// Deny still applies. The vendor's exact outcome table is runtime-only and unverified (differential test T4).
        public var alertOnUnsatisfiedStoredRequirement = false
        /// Rows 11 and 24: for the vendor `example.com.` is another name than `example.com`. They are the same host, and the filter reports a
        /// name as the program wrote it, so here a program cannot step around a rule by adding the dot. `significant` is the vendor's way.
        public var trailingDot: HostnameNormalizer.TrailingDot = .stripOne
        /// Rows 15 and 25: the vendor's local-network test does not use adapter or interface information. Set true to also
        /// treat `Flow.isLocalNetwork == true` as local (the clone's pre-spec behaviour).
        public var adapterLocalNetworkFlagCounts = false
        public init() {}
    }

    private(set) var compiled: CompiledPolicy
    private var ledger = LifetimeLedger()
    private var matcher: RuleMatcher { RuleMatcher(compiled: compiled) }

    /// Validates the policy (`PolicyValidator`) and throws what it throws.
    public init(policy: Policy, options: Options = Options()) throws {
        self.init(compiled: try PolicyValidator.validate(policy, options: options))
    }

    /// An engine over a policy already validated, for a caller that also builds a `DNSBlockMatcher` from it.
    public init(compiled: CompiledPolicy) { self.compiled = compiled }

    // MARK: Rule removal (spec row 19)

    /// Removes the rules the event would delete and returns their IDs (sorted).
    @discardableResult
    public mutating func apply(_ event: LifetimeEvent) -> [String] {
        let doomed = LifetimeLedger.removes(event)
        let removed = compiled.policy.rules.filter(doomed).map(\.id).sorted()
        compiled.removeRules(where: doomed)
        return removed
    }

    // MARK: Evaluation

    /// Decides `flow` and records the once-rule it consumes, so a repeat of the flow gets the same answer.
    public mutating func evaluate(_ flow: Flow) -> Decision {
        if let previous = ledger.decision(forFlow: flow.id) { return previous }
        let (decision, consumed) = decide(flow)
        if let consumed { ledger.consume(consumed, by: decision) }
        return decision
    }

    /// The decision for `flow` and the once-rule it consumes. Records nothing (SRP-CORE-02). `omission` leaves rules out, for an explanation.
    func decide(_ flow: Flow, leavingOut omission: RuleOmission? = nil) -> (decision: Decision, consumes: String?) {
        // Row 14: with the filter off everything is allowed and no rule is looked at.
        guard compiled.policy.filterEnabled != false else {
            return (.filterDisabled(flowID: flow.id), nil)
        }
        let matcher = matcher
        let names = matcher.evaluationNames(flow)
        let lifetime = LifetimeFacts(flow, consumedOnceRules: ledger.consumedOnceRules)
        let mode = compiled.policy.mode ?? .interactive
        do {
            let evaluations = try nameEvaluations(flow, names: names, matcher: matcher, lifetime: lifetime, leavingOut: omission)
            var verdict = Verdict(combining: evaluations, mode: mode)
            verdict.applyRequirementOverlay(flow, options: compiled.options, mode: mode)
            let presentation = PresentationMatcher(matcher: matcher).matches(flow, names: names, action: verdict.action, lifetime: lifetime)
            let consumes = verdict.consumable.flatMap { $0.lifetime?.kind == .once ? $0.id : nil }
            return (makeDecision(flow, evaluations, verdict, presentation, matcher), consumes)
        } catch {
            let decision = Decision(
                flowID: flow.id, action: .ask, ruleID: nil, matchingRuleIDs: [], reason: "Recovered selection could not be evaluated", hideFromMonitor: false,
                notify: false, playSound: false, selectionStatus: .unresolved, unresolvedRuleIDs: [], limitations: [String(describing: error)])
            return (decision, nil)
        }
    }

    /// One evaluation per name (row 12). The asserted name, or without one a suspected name, is adopted only if it yields a deny. A TCP
    /// connection may mean any of the sites at its address, so it is denied by suspicion only when every name known there is denied.
    private func nameEvaluations(
        _ flow: Flow, names: [String?], matcher: RuleMatcher, lifetime: LifetimeFacts, leavingOut omission: RuleOmission?
    ) throws -> [NameEvaluation] {
        let ranking = CandidateRanking(compiled: compiled)
        func evaluate(_ name: String?) throws -> NameEvaluation {
            var rules = compiled.index.filterCandidates(for: name, at: flow.remoteAddress).map { compiled.policy.rules[$0] }
            if let omission { rules.removeAll { omission.covers(ruleID: $0.id, groupID: $0.groupID) } }
            return try NameEvaluation(flow, name: name, rules: rules, matcher: matcher, ranking: ranking, lifetime: lifetime)
        }
        let evaluations = try names.map(evaluate)
        if flow.connectName == nil, flow.direction == .outgoing, compiled.options.adoptAssertedNameOnlyToDeny {
            let unconfirmed = flow.assertedHostname.map { [$0] } ?? flow.suspectedHostnames ?? []
            let needsAll = flow.assertedHostname == nil && flow.transport != .udp
            var denied: NameEvaluation?
            for name in unconfirmed.map(matcher.normalize) where !name.isEmpty {
                let probe = try evaluate(name)
                if probe.kind == .deny {
                    denied = denied ?? probe
                    if !needsAll { break }
                } else if needsAll {
                    return evaluations
                }
            }
            if let denied { return [denied] }
        }
        return evaluations
    }

    private func makeDecision(
        _ flow: Flow, _ evaluations: [NameEvaluation], _ verdict: Verdict, _ presentation: PresentationMatcher.Matches, _ matcher: RuleMatcher
    ) -> Decision {
        let primary = evaluations[0]
        let matched = Set(evaluations.flatMap(\.candidateIDs)).union(presentation.matched)
        let alternates = (verdict.combined == .ask || verdict.combined == .noMatch) ? primary.alternates : []
        var hit: BlocklistHit? = nil
        if verdict.combined == .deny || verdict.combined == .allow, let first = primary.outcomes.first, matcher.isBlocklistEntry(first) {
            hit = BlocklistHit(kind: CandidateRanking.hitKind(first.destination?.kind), groupID: first.groupID, entry: first.destination?.allValues.first)
        }
        let named =
            evaluations.count > 1
            ? evaluations.map { NameResult(name: $0.name, kind: $0.kind, ruleID: $0.outcomes.count == 1 ? $0.outcomes[0].id : nil) } : nil
        var refused: String? = nil
        if verdict.action == .deny, flow.connectName == nil, flow.verifiedHostnames?.isEmpty != false, flow.assertedHostname == nil,
            [.host, .domain].contains(primary.outcomes.first?.destination?.kind)
        {
            refused = primary.name
        }
        return Decision(
            flowID: flow.id, action: verdict.action, ruleID: verdict.ruleID, matchingRuleIDs: matched.sorted(), reason: verdict.reason,
            hideFromMonitor: !presentation.hide.isEmpty, notify: !presentation.notify.isEmpty, playSound: !presentation.sound.isEmpty,
            selectionStatus: verdict.status, unresolvedRuleIDs: verdict.unresolvedIDs, limitations: verdict.limitations.nonEmpty,
            alternateRuleIDs: alternates.isEmpty ? nil : alternates.map(\.id), warnings: verdict.warnings.nonEmpty, nameResults: named,
            hidingRuleIDs: presentation.hide.nonEmpty, notifyingRuleIDs: presentation.notify.nonEmpty, soundRuleIDs: presentation.sound.nonEmpty,
            blocklistHit: hit, noRuleMatched: (!verdict.contradictory && verdict.combined == .noMatch) ? true : nil,
            deniedHostname: refused)
    }
}

private extension Array {
    var nonEmpty: [Element]? { isEmpty ? nil : self }
}
