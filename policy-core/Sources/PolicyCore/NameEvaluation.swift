import Foundation

/// The filter's result for one of a flow's names (rows 3 to 9 and 12): the applicable candidates, the rules the ranking credits, the
/// failed-trust alternates, and whether the result is unresolved. `PolicyEngine` combines one of these per name.
struct NameEvaluation {
    var name: String?
    var kind: EvaluationKind
    var outcomes: [Rule]
    var limitations: [String]
    var alternates: [Rule]
    var candidateIDs: [String]

    private enum TrustStatus { case notRequired, trusted, failed, unknown }

    /// `rules` are the ones that can match, each with its index in the rule list: the order that credits a tie (T1c).
    init(
        _ flow: Flow, name: String?, rules: [(position: Int, rule: Rule)], matcher: RuleMatcher, ranking: CandidateRanking, lifetime: LifetimeFacts
    ) throws {
        var positions: [String: Int] = [:]
        var ordinary: [Rule] = []
        var blocklist: [Rule] = []
        var failedTrust: [Rule] = []
        let excepting = matcher.compiled.exceptions.groups(excepting: name, at: flow.timestamp)
        // Allow rules handle a required trusted signature separately (row 6); other actions keep the clone's conjunction.
        for (position, rule) in rules
        where matcher.isEnabled(rule, for: flow, lifetime: lifetime) && matcher.identityMatches(rule, flow, ignoringTrust: rule.action == .allow)
            && matcher.destinationMatches(rule, flow, name: name) && !matcher.isExcepted(rule, groups: excepting)
        {
            positions[rule.id] = position
            if matcher.isBlocklistEntry(rule) {
                blocklist.append(rule)
            } else if rule.action == .allow && Self.trustStatus(rule, flow) == .failed {
                failedTrust.append(rule)  // row 6: non-matching, kept as alternate
            } else {
                ordinary.append(rule)
            }
        }
        func strength(_ rule: Rule) -> CandidateRanking.HitStrength {
            CandidateRanking.HitStrength(rule.destination?.kind, suffixLength: name.map { Self.suffixLength(rule, name: $0, matcher) } ?? 0)
        }
        let credit = try CandidateRanking.credit(
            ordinary: ordinary, blocklist: blocklist, position: { [positions] in positions[$0.id] ?? .max }, strength: strength,
            outranks: ranking.outranksForCertain, replaces: { try ranking.blocklistHitReplaces($0, hitKind: $1.destination?.kind) })
        self.name = name
        candidateIDs = (ordinary + blocklist).map(\.id)
        alternates = Self.alternates(failedTrust, winners: credit.winners, ranking: ranking)
        (kind, outcomes, limitations) = Self.classify(credit, flow, mode: matcher.compiled.policy.mode ?? .interactive)
    }

    /// Row 9: the longest of the rule's enabled domain values that `name` equals or lies below.
    private static func suffixLength(_ rule: Rule, name: String, _ matcher: RuleMatcher) -> Int {
        matcher.destinationNames(rule).filter { name == $0 || name.hasSuffix("." + $0) }.map(\.count).max() ?? 0
    }

    private static func trustStatus(_ rule: Rule, _ flow: Flow) -> TrustStatus {
        var required = false
        var unknown = false
        for (pattern, identity) in [(rule.process, flow.process as ProcessIdentity?), (rule.helper, flow.helper)] where pattern?.requireTrustedSignature == true
        {
            required = true
            switch identity?.signatureTrusted {
            case false?: return .failed
            case nil: unknown = true
            case true?: break
            }
        }
        return !required ? .notRequired : (unknown ? .unknown : .trusted)
    }

    /// Alternates (row 6, Medium): failed-trust allows that would have outranked every winner, best two.
    private static func alternates(_ failedTrust: [Rule], winners: [Rule], ranking: CandidateRanking) -> [Rule] {
        guard !failedTrust.isEmpty else { return [] }
        let live = failedTrust.filter { failed in !winners.contains { (try? ranking.outranksForCertain($0, failed)) == true } }
        func dominators(_ rule: Rule) -> Int { live.filter { $0.id != rule.id && (try? ranking.outranksForCertain($0, rule)) == true }.count }
        return Array(live.sorted { (dominators($0), $0.id) < (dominators($1), $1.id) }.prefix(2))
    }

    /// The result kind of the credited outcomes with the rules it rests on, and what was uncertain about it.
    private static func classify(
        _ credit: CandidateRanking.Credit<Rule>, _ flow: Flow, mode: OperationMode
    ) -> (EvaluationKind, [Rule], [String]) {
        let outcomes = credit.outcomes
        guard let first = outcomes.first else { return (.noMatch, [], []) }
        let unknownTrust = outcomes.contains { rule in
            (rule.process?.requireTrustedSignature == true && flow.process.signatureTrusted == nil)
                || (rule.helper?.requireTrustedSignature == true && flow.helper?.signatureTrusted == nil)
        }
        let actions = Set(outcomes.map { $0.action.rawValue })
        let tiedOnce = outcomes.count > 1 && outcomes.contains { $0.lifetime?.kind == .once }
        var limitations: [String] = []
        if unknownTrust { limitations.append("Trusted-signature information is missing; an allow requirement cannot be treated as satisfied") }
        if actions.count > 1 {
            limitations.append("Comparator-equal or unclassified executable-pattern candidates disagree; vendor Set tie order is not established")
        }
        if tiedOnce { limitations.append("A tied once-rule cannot be consumed without a unique selected rule") }
        if credit.winners.contains(where: {
            ($0.process != nil && ExecutableIdentifyingProperty.rank($0.process) == nil)
                || ($0.helper != nil && ExecutableIdentifyingProperty.rank($0.helper) == nil)
        }) {
            limitations.append("Executable identifying-property classes are unavailable in this schema; possible recovered pattern ranks were retained")
        }
        if mode != .interactive, outcomes.count > 1, let (kind, rules) = settledSilently(outcomes, unknownTrust: unknownTrust) {
            return (kind, rules, limitations)
        }
        if unknownTrust || actions.count > 1 || tiedOnce { return (.unresolved, outcomes, limitations) }
        return (kind(of: first.action), outcomes, limitations)
    }
    /// A tie while nobody is to be asked: the refusing rules win, between Allow and Ask the mode decides as it does for every Ask rule, and a verdict
    /// they share is applied. nil when all of them allow and one needs a signature nobody could check: that is a missing fact, not a tie.
    private static func settledSilently(_ outcomes: [Rule], unknownTrust: Bool) -> (EvaluationKind, [Rule])? {
        for action in [Action.deny, .ask] {
            let rules = outcomes.filter { $0.action == action }
            if !rules.isEmpty { return (kind(of: action), rules) }
        }
        return unknownTrust ? nil : (.allow, outcomes)
    }
    private static func kind(of action: Action) -> EvaluationKind {
        switch action {
        case .allow: .allow
        case .deny: .deny
        case .ask: .ask
        }
    }
}
