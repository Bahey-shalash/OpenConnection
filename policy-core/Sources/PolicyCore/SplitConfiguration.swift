import Foundation

/// A configuration taken apart for storage: the large blocklists on one side, everything else on the other. `joined` puts every rule
/// back where it was, because the order of the rules decides which of two equal ones is credited.
struct SplitConfiguration: Codable {
    /// The configuration without the rules that are stored apart.
    var configuration: Configuration
    var lists: [ListReference]
    /// The groups whose list was lost and is not back yet. Absent when there is none, as in files of earlier builds, which skip it.
    var emptied: [String]?

    struct ListReference: Codable, Equatable {
        var groupID: String
        /// The name of the list's file (`BlocklistFile.name`), empty until it is known.
        var file: String
        /// Where the list's rules stand in the whole rule list, in order.
        var runs: [Run]
        var count: Int { runs.reduce(0) { $0 + $1.count } }
    }
    struct Run: Codable, Equatable {
        var start: Int
        var count: Int
    }

    /// A list this long is stored apart. Shorter ones cost nothing to rewrite, and a configuration without a long list keeps the format of
    /// earlier builds.
    static let separateFrom = 1_000

    /// The parts of `whole`, and the rules of each separate list in the order of `lists`.
    static func split(_ whole: Configuration) -> (parts: SplitConfiguration, rules: [[Rule]]) {
        let blocklists = Set((whole.policy.groups ?? []).filter(\.isBlocklist).map(\.id))
        var counts: [String: Int] = [:]
        for rule in whole.policy.rules { if let id = rule.groupID, blocklists.contains(id) { counts[id, default: 0] += 1 } }
        let separate = counts.filter { $0.value >= separateFrom }.keys.sorted()
        guard !separate.isEmpty else { return (SplitConfiguration(configuration: whole, lists: []), []) }
        let slots = Dictionary(uniqueKeysWithValues: separate.enumerated().map { ($1, $0) })
        var lists = separate.map { ListReference(groupID: $0, file: "", runs: []) }
        var listRules = separate.map { id in
            var rules: [Rule] = []
            rules.reserveCapacity(counts[id] ?? 0)
            return rules
        }
        var rest: [Rule] = []
        for (position, rule) in whole.policy.rules.enumerated() {
            guard let id = rule.groupID, let slot = slots[id] else {
                rest.append(rule)
                continue
            }
            if let last = lists[slot].runs.last, last.start + last.count == position {
                lists[slot].runs[lists[slot].runs.count - 1].count += 1
            } else {
                lists[slot].runs.append(Run(start: position, count: 1))
            }
            listRules[slot].append(rule)
        }
        var configuration = whole
        configuration.policy.rules = rest
        return (SplitConfiguration(configuration: configuration, lists: lists), listRules)
    }

    /// Names `list`, whose rules are not in memory, behind all the others: the places of the rules around it have moved since it was read.
    mutating func append(_ list: ListReference) {
        let end = configuration.policy.rules.count + lists.reduce(0) { $0 + $1.count }
        lists.append(ListReference(groupID: list.groupID, file: list.file, runs: [Run(start: end, count: list.count)]))
    }

    /// The whole configuration. Throws when the lists do not fit the places recorded for them.
    func joined(with listRules: [[Rule]]) throws -> Configuration {
        guard !lists.isEmpty else { return configuration }
        guard listRules.count == lists.count, zip(lists, listRules).allSatisfy({ $0.count == $1.count }) else {
            throw ConfigurationStoreError.malformedEnvelope
        }
        let runs = lists.enumerated().flatMap { slot, list in list.runs.map { (slot: slot, run: $0) } }.sorted { $0.run.start < $1.run.start }
        var whole = configuration
        var rules: [Rule] = []
        rules.reserveCapacity(configuration.policy.rules.count + listRules.reduce(0) { $0 + $1.count })
        var rest = configuration.policy.rules[...]
        var unread = listRules.map { $0[...] }
        for (slot, run) in runs {
            let gap = run.start - rules.count
            guard gap >= 0, gap <= rest.count, run.count > 0, run.count <= unread[slot].count else { throw ConfigurationStoreError.malformedEnvelope }
            rules += rest.prefix(gap)
            rest = rest.dropFirst(gap)
            rules += unread[slot].prefix(run.count)
            unread[slot] = unread[slot].dropFirst(run.count)
        }
        rules += rest
        whole.policy.rules = rules
        return whole
    }
}
