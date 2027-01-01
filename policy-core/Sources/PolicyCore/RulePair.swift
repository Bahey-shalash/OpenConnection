import Foundation

/// One choice kept as two rules, because no single rule names a program both by its path and by its signature wherever it stands. The second
/// has the id of the first and a suffix. Lists show only the first, and whatever happens to one happens to both.
public enum RulePair {
    public static let suffix = ".second"
    public static func first(of id: String) -> String { id.hasSuffix(suffix) ? String(id.dropLast(suffix.count)) : id }
    public static func partner(of id: String) -> String { id.hasSuffix(suffix) ? first(of: id) : id + suffix }
}

extension RuleList {
    /// Whether the rule is the second of two that are both here. One that says something else than the first is a rule of its own, which lists
    /// show: nothing may hide behind an ID.
    public func isSecond(_ id: String) -> Bool {
        guard id.hasSuffix(RulePair.suffix), let second = rule(id), let first = rule(RulePair.first(of: id)) else { return false }
        return first.action == second.action && first.destination == second.destination && first.lifetime == second.lifetime
            && (first.enabled != false) == (second.enabled != false) && first.groupID == second.groupID && first.profileID == second.profileID
            && first.ports == second.ports && first.presentation == second.presentation
    }
    /// The rules as lists show them.
    public var firsts: [Rule] { filter { !isSecond($0.id) } }
    /// How many rules a person sees.
    public var shownCount: Int { count - individual.count { isSecond($0.id) } }
    /// `ids`, each followed by the rule that goes with it.
    public func withPartners(_ ids: [String]) -> [String] {
        var seen: Set<String> = []
        return ids.flatMap { id in rule(RulePair.partner(of: id)) == nil ? [id] : [id, RulePair.partner(of: id)] }.filter { seen.insert($0).inserted }
    }
    /// The second rule after the first was changed to `first`: the same, for the program as it was named. nil when it goes, because the first now
    /// names another program.
    public func second(after first: Rule) -> Rule? {
        guard let old = rule(first.id), var second = rule(first.id + RulePair.suffix) else { return nil }
        guard old.process == first.process, old.helper == first.helper else { return nil }
        let (id, process, helper) = (second.id, second.process, second.helper)
        second = first
        (second.id, second.process, second.helper) = (id, process, helper)
        return second
    }
}
