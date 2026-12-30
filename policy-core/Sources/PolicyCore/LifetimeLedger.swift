import Foundation

/// The once-rules flows have consumed and the decisions repeats of those flows get (row 19). Whether a lifetime is in effect for one flow is
/// `RuleMatcher.lifetimeInEffect`.
struct LifetimeLedger: Sendable {
    private(set) var consumedOnceRules: Set<String> = []
    private var onceDecisions: [String: Decision] = [:]

    /// The decision a once-rule gave this flow before: a repeat of the flow is answered the same way.
    func decision(forFlow id: String) -> Decision? { onceDecisions[id] }

    /// Records that `decision` consumed the once-rule `ruleID`.
    mutating func consume(_ ruleID: String, by decision: Decision) {
        consumedOnceRules.insert(ruleID)
        onceDecisions[decision.flowID] = decision
    }
}
