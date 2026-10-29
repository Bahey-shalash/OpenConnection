import Foundation

/// The rule priorities a person can choose (row 5) and what the engine makes of them: a higher priority beats a lower one however specific
/// either rule is.
public enum RulePriority {
    public static let regular = 0
    public static let high = 1
    public static let extraHigh = 2
    /// The lowest priority at which an allow rule beats a blocklist hit (row 7: only rules above Regular, and direct IP rules, do).
    public static let overridesBlocklist = high
}
