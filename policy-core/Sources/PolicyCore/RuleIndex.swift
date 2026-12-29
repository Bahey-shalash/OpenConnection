import Foundation

/// Where in the rule list to look for the rules a flow can match, so a blocklist of hundreds of thousands of names costs a few hash
/// probes per connection and not a walk over every rule. It only narrows the search: it gives a superset of the matching rules, in
/// rule-list order, and `RuleMatcher` still judges each one, so what matches and what is credited are the same with or without it.
struct RuleIndex: Sendable {
    /// Filter rules a name alone cannot find: any, address, local-network, multicast, broadcast and Bonjour destinations.
    private var unnamed: [Int] = []
    /// Filter rules with a host or domain destination, by each of their names (lowercase ACE). Nearly every name of a blocklist belongs to
    /// one rule, so the first rule is held inline and only the further ones cost an array.
    private var firstByName: [String: Int32] = [:]
    private var furtherByName: [String: [Int]] = [:]
    /// Rules that hide a connection, notify or play a sound (`PresentationMatcher`). A blocklist entry never does.
    private(set) var presenting: [Int] = []

    /// `names` gives the host and domain values of a rule in the form the lookups use (`CompiledPolicy.names`).
    init(_ rules: [Rule], names: (Rule) -> [String]) {
        for (position, rule) in rules.enumerated() where rule.bpfTarget != true {
            if PresentationMatcher.presents(rule) { presenting.append(position) }
            guard rule.presentation == nil else { continue }
            switch rule.destination?.kind {
            case .host, .domain: for name in names(rule) { add(position, under: name) }
            default: unnamed.append(position)
            }
        }
    }

    private mutating func add(_ position: Int, under name: String) {
        // A list longer than Int32 cannot be stored in memory as rules; the fallback only keeps the conversion from trapping.
        if firstByName[name] == nil, let compact = Int32(exactly: position) {
            firstByName[name] = compact
        } else {
            furtherByName[name, default: []].append(position)
        }
    }

    /// Positions of the filter rules that can match a flow to `name` (normalized), or to an address without a known name, ascending.
    func filterCandidates(for name: String?) -> [Int] {
        guard let name else { return unnamed }
        let found = namedCandidates(for: name)
        return found.isEmpty ? unnamed : found.union(unnamed).sorted()
    }

    /// Positions of the filter rules that name `name` or one of its parents.
    func namedCandidates(for name: String) -> Set<Int> {
        var found: Set<Int> = []
        for suffix in DNSBlockMatcher.suffixes(of: name) {
            if let first = firstByName[suffix] { found.insert(Int(first)) }
            if let further = furtherByName[suffix] { found.formUnion(further) }
        }
        return found
    }
}
