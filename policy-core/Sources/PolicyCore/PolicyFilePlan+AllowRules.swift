import Foundation

/// A name of the file's lists that an allow rule of the user names too, so it may get through although a list has it.
public struct AllowedListName: Codable, Hashable, Sendable {
    /// The listed name, or a name below one that the rule allows by itself.
    public let name: String
    public let ruleID: String
}

extension PolicyFilePlan {
    /// The names of the lists that an allow rule in `current` covers in whole or in part, sorted. Rules that are switched off, have ended or
    /// name no server are left out. A rule can be limited to a program, a port or a user, so a name here is not certain to get through.
    public func allowedNames(in current: Configuration, now: Date) throws -> [AllowedListName] {
        let matcher = RuleMatcher(compiled: try PolicyValidator.validate(current.policy, options: PolicyEngine.Options()))
        let listed = lists.map { $0.group.enabled ? Set($0.list.names) : [] }
        var found: [AllowedListName] = []
        var domains: [String: [String]] = [:]
        for rule in current.policy.rules.individual where rule.action == .allow && matcher.isFilterRule(rule) && matcher.isSwitchedOn(rule) {
            guard rule.lifetime?.hasExpired(at: now) != true, let kind = rule.destination?.kind, kind == .host || kind == .domain else { continue }
            for name in matcher.destinationNames(rule) {
                if listed.contains(where: { BlocklistParser.covers($0, name) }) { found.append(AllowedListName(name: name, ruleID: rule.id)) }
                if kind == .domain { domains[name, default: []].append(rule.id) }
            }
        }
        // Listed names below an allowed domain. The domain itself, when listed, is there already.
        if !domains.isEmpty {
            for name in Set(listed.joined()) {
                var rest = Substring(name)
                while let dot = rest.firstIndex(of: ".") {
                    rest = rest[rest.index(after: dot)...]
                    for id in domains[String(rest)] ?? [] { found.append(AllowedListName(name: name, ruleID: id)) }
                }
            }
        }
        // A rule for `example.com` and `ads.example.com` covers a name twice.
        return Set(found).sorted { ($0.name, $0.ruleID) < ($1.name, $1.ruleID) }
    }
}
