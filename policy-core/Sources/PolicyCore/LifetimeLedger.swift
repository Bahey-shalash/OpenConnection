import Foundation

/// Events that remove rules, modelling the vendor daemon's cleanup (spec row 19). The vendor matcher never reads
/// lifetimes: the daemon deletes expired and temporary rules, and the clone evaluates lifetimes only as a
/// compatibility check for callers that do not deliver these events.
public enum LifetimeEvent: Sendable {
    /// The earliest-expiry timer fired: untilDate rules whose deadline is earlier than `now` are removed.
    /// A rule whose deadline equals `now` is still live (High confidence).
    case timeAdvanced(to: Date)
    /// Start-up sweep: untilProcessExit, untilLogin, untilLogout and untilRestart rules go at once, untilDate rules
    /// are checked against `now` (High for the sweep result, Medium for which event triggers it).
    case daemonSweep(now: Date)
    /// A client connected: untilLogin rules are collected (Medium: inferred from the connection-setup routine).
    case clientConnected
    case processExited(instanceID: String)
    case loggedOut(sessionID: String)
    case restarted
}

/// Rule lifetimes over time (row 19): the once-rules flows have consumed, the decisions repeats of those flows get, and which rules a
/// lifetime event removes. Whether a lifetime is in effect for one flow is `RuleMatcher.lifetimeInEffect`.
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

    /// The earliest deadline among untilDate rules: when the vendor's expiry timer would fire next.
    static func nextExpiry(_ rules: [Rule]) -> Date? { rules.compactMap { $0.lifetime?.kind == .untilDate ? $0.lifetime?.deadline : nil }.min() }

    /// The rules `event` deletes.
    static func removes(_ event: LifetimeEvent) -> (Rule) -> Bool {
        func expired(_ rule: Rule, _ now: Date) -> Bool { rule.lifetime?.hasExpired(at: now) == true }
        switch event {
        case .timeAdvanced(let now): return { expired($0, now) }
        case .daemonSweep(let now):
            return { rule in
                guard let kind = rule.lifetime?.kind else { return false }
                return kind.requiresToken || expired(rule, now)
            }
        case .clientConnected: return { $0.lifetime?.kind == .untilLogin }
        case .processExited(let id): return { $0.lifetime?.kind == .untilProcessExit && $0.lifetime?.token == id }
        case .loggedOut(let id): return { $0.lifetime?.kind == .untilLogout && $0.lifetime?.token == id }
        case .restarted: return { $0.lifetime?.kind == .untilRestart }
        }
    }
}
