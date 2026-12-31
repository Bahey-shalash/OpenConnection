import Foundation

/// The names a set of blocklists blocks, each with all below it. Entries and lists that are switched off do not count.
struct NameCoverage {
    private struct List {
        let group: RuleGroup
        var domains: Set<String> = []
        /// Names blocked without those below them.
        var hosts: Set<String> = []

        func holds(_ name: String) -> Bool { hosts.contains(name) || BlocklistParser.covers(domains, name) }
        /// Whether nothing takes a name of the list away in any profile.
        var blocksEverywhere: Bool { group.disabledInProfiles?.isEmpty != false && group.exceptions?.isEmpty != false }
    }
    /// What an exception with an end counts for. The plan has no clock, so each side of a comparison takes the answer that warns.
    private enum Expiring { case ignored, counted }

    /// Every name of every blocklist, by group, switched off or not.
    private(set) var names: [String: [String]] = [:]
    /// The names switched off in each group: in the group's own list or as an entry.
    private(set) var disabled: [String: Set<String>]
    private var lists: [String: List]

    init(_ policy: Policy, groups: [RuleGroup]) {
        let known = Dictionary(groups.filter(\.isBlocklist).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        disabled = known.mapValues { Set($0.disabledDomains ?? []) }
        lists = known.filter(\.value.enabled).mapValues { List(group: $0) }
        for rule in policy.rules {
            guard let id = rule.groupID, let group = known[id], let destination = rule.destination else { continue }
            // An entry of a restored backup can hold several names.
            for name in destination.allValues {
                if destination.kind == .domain {
                    names[id, default: []].append(name)
                    if rule.enabled == false { disabled[id, default: []].insert(name) }
                    if disabled[id]?.contains(name) != true { lists[id]?.domains.insert(name) }
                } else if destination.kind == .host, rule.enabled != false, group.disabledHosts?.contains(name) != true {
                    lists[id]?.hosts.insert(name)
                }
            }
        }
    }
    mutating func add(_ listed: [String], of group: RuleGroup, except off: Set<String>) {
        guard group.enabled else { return }
        lists[group.id] = List(group: group, domains: Set(listed).subtracting(off))
    }

    /// Whether any list holds the name, whatever its exceptions and the profiles it is off in.
    func covers(_ name: String) -> Bool { lists.values.contains { $0.holds(name) } }

    /// Whether `name`, or a name below it, is blocked here and not in `after` while one of `profiles` or none is in force: the lists that
    /// still hold it can be off in a profile or have an exception for it.
    func loses(_ name: String, in after: NameCoverage, profiles: [String]) -> Bool {
        if after.lists.values.contains(where: { $0.blocksEverywhere && $0.holds(name) }) { return false }
        // Below `name` the answer changes only at the name of an exception, and there for the name itself or for all below it.
        let below = (exceptionNames + after.exceptionNames).filter { $0.hasSuffix("." + name) }
        let points = Set([name] + below).flatMap { [$0, "*." + $0] }
        return ([nil] + profiles).contains { profile in
            points.contains { blocks($0, in: profile, .ignored) && !after.blocks($0, in: profile, .counted) }
        }
    }

    private var exceptionNames: [String] { lists.values.flatMap { ($0.group.exceptions ?? []).compactMap(Self.normalized) } }
    private static func normalized(_ exception: ListException) -> String? { HostnameNormalizer.aceName(exception.name, trailingDot: .stripOne) }

    private func blocks(_ name: String, in profile: String?, _ expiring: Expiring) -> Bool {
        lists.values.contains { list in
            guard profile.map(list.group.isDisabled(inProfile:)) != true, list.holds(name) else { return false }
            return !(list.group.exceptions ?? []).contains { exception in
                guard exception.holds(inProfile: profile), exception.expiresAt == nil || expiring == .counted, let excepted = Self.normalized(exception)
                else { return false }
                return name == excepted || exception.includesSubdomains == true && name.hasSuffix("." + excepted)
            }
        }
    }
}
