import Foundation

/// The filter's answer for a flow before presentation: the per-name results combined, turned into an action
/// under the operation mode, then the stored-requirement overlay. It records nothing: the once-rule it credits is
/// consumed by `PolicyEngine.evaluate` after the decision is made.
struct Verdict {
    var action: Action
    var status: SelectionStatus
    var reason: String
    var ruleID: String?
    var unresolvedIDs: [String]?
    var limitations: [String]
    var warnings: [DecisionWarning] = []
    /// The rule credited for certain. A once-rule here is consumed when the decision is committed.
    var consumable: Rule?
    /// The combined result kind, and whether the names disagreed.
    let combined: EvaluationKind
    let contradictory: Bool
    private static let rankedReason = "Highest-ranked matching rule"

    init(combining evaluations: [NameEvaluation], mode: OperationMode) {
        let primary = evaluations[0]
        let kinds = Set(evaluations.map(\.kind))
        limitations = Array(Set(evaluations.flatMap(\.limitations))).sorted()
        // Identical results agree; anything else is a contradiction. An unresolved result of our own wins.
        contradictory = !kinds.contains(.unresolved) && kinds.count > 1
        combined = kinds.contains(.unresolved) ? .unresolved : (contradictory ? .noMatch : primary.kind)
        let modeAction: Action =
            switch mode {
            case .interactive: .ask
            case .silentAllow: .allow
            case .silentDeny: .deny
            }
        action = modeAction
        status = .operationMode
        if contradictory {
            // No common result among the names; mode handling applies.
            warnings.append(.contradictoryHostnameResults)
            reason = "No common result for the evaluated names; operation mode applies"
            return
        }
        switch combined {
        case .unresolved:
            action = .ask
            status = .unresolved
            reason = "Selection requires unresolved identity, hostname or tie facts"
            unresolvedIDs = primary.outcomes.isEmpty ? nil : primary.outcomes.map(\.id).sorted()
        case .allow, .deny, .ask:
            reason = Self.rankedReason
            credit(primary.outcomes, mode: mode)
        case .noMatch:
            reason = "No matching rule; operation mode applies"
        }
    }

    /// Candidates that share a verdict: the first rule in list order gets the attribution, as in Little Snitch; the tie stays visible
    /// in the status and limitations.
    private mutating func credit(_ outcomes: [Rule], mode: OperationMode) {
        let unique = outcomes.first
        let tied = outcomes.count > 1
        if combined == .ask {
            // An Ask winner follows the operation mode like a missing rule.
            status = mode == .interactive ? (unique != nil ? .mappedComparator : .ambiguousAttribution) : .operationMode
            if mode != .interactive { reason = "Ask rule; operation mode applies" }
            if mode == .interactive { ruleID = unique?.id }
            if tied, mode == .interactive { status = .ambiguousAttribution }
        } else {
            action = outcomes[0].action
            status = tied ? .ambiguousAttribution : .mappedComparator
            ruleID = unique?.id
        }
        if tied {
            unresolvedIDs = outcomes.map(\.id).sorted()
            limitations.append(
                "Matching candidates share a verdict; the first in rule-list order is credited")
        }
        if mode == .interactive || combined != .ask { consumable = unique }
    }

    /// An unsatisfied stored code requirement keeps an Allow rule from applying silently, as in Little Snitch: Alert and Silent Allow
    /// show the identity alert; Silent Deny denies without one. Deny passes through unchanged. The option stays off in the bare
    /// engine; the service turns it on when it guards identities.
    mutating func applyRequirementOverlay(_ flow: Flow, options: PolicyEngine.Options, mode: OperationMode) {
        let requirementUnsatisfied = flow.process.storedRequirement == .unsatisfied || flow.helper?.storedRequirement == .unsatisfied
        if options.alertOnUnsatisfiedStoredRequirement, requirementUnsatisfied, combined != .deny, combined != .unresolved {
            action = mode == .silentDeny ? .deny : .ask
            warnings.append(.identityRequirementUnsatisfied)
            limitations.append(
                mode == .silentDeny
                    ? "A stored code requirement is unsatisfied; Silent Deny denies without an alert"
                    : "A stored code requirement is unsatisfied; the flow goes to the identity alert")
        } else if mode == .silentAllow, action == .allow, status == .operationMode, !options.alertOnUnsatisfiedStoredRequirement {
            limitations.append(
                "Silent Allow does not check stored code requirements; Options.alertOnUnsatisfiedStoredRequirement turns the check on")
        }
    }
}
