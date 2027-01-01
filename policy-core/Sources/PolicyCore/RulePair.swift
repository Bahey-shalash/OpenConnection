import Foundation

/// One choice kept as two rules, because no single rule names a program both by its path and by its signature wherever it stands. The second
/// has the id of the first and a suffix. Lists show only the first, and whatever happens to one happens to both.
public enum RulePair {
    public static let suffix = ".second"
    public static func first(of id: String) -> String { id.hasSuffix(suffix) ? String(id.dropLast(suffix.count)) : id }
    public static func partner(of id: String) -> String { id.hasSuffix(suffix) ? first(of: id) : id + suffix }

    /// The rules for a block that names its programs by signature alone. The filter cannot always check it, as after an update in place, and only
    /// one by path holds then. Any other rule stays as it is.
    public static func rules(for rule: Rule, path: String?, helperPath: String?) -> [Rule] {
        guard rule.action == .deny else { return [rule] }
        var (first, second) = (rule, rule)
        if let path, isSignature(rule.process) { first.process = IdentityPattern(path: path) }
        if let helperPath, isSignature(rule.helper) { first.helper = IdentityPattern(path: helperPath) }
        second.id += suffix
        return belong(first, second) ? [first, second] : [rule]
    }

    /// Whether `second` only names a program of `first` the other way round, one by path and one by signature, and says nothing else that `first`
    /// does not. Its ID alone hides no rule: anybody can write one.
    static func belong(_ first: Rule, _ second: Rule) -> Bool {
        var rest = second
        (rest.id, rest.process, rest.helper, rest.notes, rest.isApproved) = (first.id, first.process, first.helper, first.notes, first.isApproved)
        if first.userID == nil { rest.userID = nil }
        if first.direction == nil { rest.direction = nil }
        if (first.enabled != false) == (second.enabled != false) { rest.enabled = first.enabled }
        if (first.priority ?? 0) == (second.priority ?? 0) { rest.priority = first.priority }
        guard rest == first else { return false }
        let names = [(first.process, second.process), (first.helper, second.helper)]
        return names.contains(where: areTwoNames) && names.allSatisfy { $0 == $1 || areTwoNames($0, $1) }
    }
    private static func areTwoNames(_ one: IdentityPattern?, _ other: IdentityPattern?) -> Bool {
        guard let one, let other else { return false }
        let (path, signed) = one.codeIdentifier == nil ? (one, other) : (other, one)
        guard path.path != nil, path.codeIdentifier == nil, path.teamIdentifier == nil else { return false }
        return signed.codeIdentifier != nil && signed.teamIdentifier != nil && (signed.path == nil || signed.path == path.path)
    }
    private static func isSignature(_ name: IdentityPattern?) -> Bool {
        name.map { $0.path == nil && $0.codeIdentifier != nil && $0.teamIdentifier != nil } ?? false
    }
}

extension RuleList {
    /// Whether the rule is the second of two that are both here.
    public func isSecond(_ id: String) -> Bool {
        guard id.hasSuffix(RulePair.suffix), let second = rule(id), let first = rule(RulePair.first(of: id)) else { return false }
        return RulePair.belong(first, second)
    }
    /// The IDs of all those.
    public var secondIDs: Set<String> {
        let named = individual.filter { $0.id.hasSuffix(RulePair.suffix) }
        guard !named.isEmpty else { return [] }
        let firsts = Dictionary(
            rules(withIDs: Set(named.map { RulePair.first(of: $0.id) })).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return Set(named.filter { second in firsts[RulePair.first(of: second.id)].map { RulePair.belong($0, second) } ?? false }.map(\.id))
    }
    /// The rules as lists show them.
    public var firsts: [Rule] {
        let seconds = secondIDs
        return filter { !seconds.contains($0.id) }
    }
    /// How many rules a person sees.
    public var shownCount: Int { count - secondIDs.count }
    /// `ids`, each followed by the rule that goes with it.
    public func withPartners(_ ids: [String]) -> [String] {
        var seen: Set<String> = []
        let near = Set(rules(withIDs: Set(ids.map(RulePair.partner))).map(\.id))
        return ids.flatMap { id in
            let partner = RulePair.partner(of: id)
            return near.contains(partner) && isSecond(RulePair.first(of: id) + RulePair.suffix) ? [id, partner] : [id]
        }.filter { seen.insert($0).inserted }
    }
    /// A first that was edited to block no longer: it takes the name of its second. An allow goes by the signature, which nobody else can show,
    /// and not by a path that any program can stand at. One that was given another program keeps it.
    public func turned(_ first: Rule) -> Rule {
        let id = first.id + RulePair.suffix
        guard first.action != .deny, isSecond(id), let old = rule(first.id), old.action == .deny, let second = rule(id),
            old.process == first.process, old.helper == first.helper
        else { return first }
        var first = first
        (first.process, first.helper) = (second.process, second.helper)
        return first
    }
    /// The second rule after the first was changed to `first`: the same, for the program as it was named. nil when it goes, because the first now
    /// names another program, and where there was none.
    public func second(after first: Rule) -> Rule? {
        let id = first.id + RulePair.suffix
        guard isSecond(id), let old = rule(first.id), let second = rule(id), old.process == first.process, old.helper == first.helper else { return nil }
        var changed = first
        (changed.id, changed.process, changed.helper) = (id, second.process, second.helper)
        return changed
    }
}
