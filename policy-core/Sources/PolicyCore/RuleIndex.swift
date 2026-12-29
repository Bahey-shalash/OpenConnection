import Foundation

/// Where in the rule list to look for the rules a flow can match, so a blocklist of hundreds of thousands of names or networks costs a few
/// hash probes per connection and not a walk over every rule. It only narrows the search: it gives a superset of the matching rules, in
/// rule-list order, and `RuleMatcher` still judges each one, so what matches and what is credited are the same with or without it.
struct RuleIndex: Sendable {
    /// Filter rules that every flow has to look at: any, local-network, multicast, broadcast and Bonjour destinations, and address ranges
    /// that are no single network.
    private var always: [Int] = []
    private var networks = NetworkIndex()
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
            case .ip, .cidr: if !networks.add(position, values: rule.destination?.allValues ?? []) { always.append(position) }
            default: always.append(position)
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

    /// Positions of the filter rules that can match a flow to `address` with the name `name` (normalized; nil when it has none), ascending.
    func filterCandidates(for name: String?, at address: String) -> [Int] {
        var found = name.map(namedCandidates) ?? []
        networks.collect(address, into: &found)
        return found.isEmpty ? always : found.union(always).sorted()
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

/// The rules with address destinations by network: one table for each prefix length that occurs, so an address is looked up once in each.
private struct NetworkIndex: Sendable {
    private struct Length: Hashable {
        let bytes: Int
        let prefix: Int
    }
    private var tables: [Length: [[UInt8]: [Int]]] = [:]

    /// Adds a rule under all of its values. False, with nothing added, when one of them is no single address or network.
    mutating func add(_ position: Int, values: [String]) -> Bool {
        let networks = values.compactMap(Self.network)
        guard !networks.isEmpty, networks.count == values.count else { return false }
        for (length, base) in networks where tables[length]?[base]?.last != position { tables[length, default: [:]][base, default: []].append(position) }
        return true
    }

    func collect(_ address: String, into found: inout Set<Int>) {
        guard !tables.isEmpty, let bytes = IPAddress(address)?.bytes else { return }
        for (length, table) in tables where length.bytes == bytes.count {
            if let positions = table[Self.masked(bytes, length.prefix)] { found.formUnion(positions) }
        }
    }

    private static func network(_ value: String) -> (Length, [UInt8])? {
        let parts = value.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        let known: (address: IPAddress, prefix: Int)? =
            switch parts.count {
            case 1: IPAddress(value).map { ($0, $0.bytes.count * 8) }
            case 2: Int(parts[1]).flatMap { IPAddress.network(parts[0], prefix: $0) }
            default: nil
            }
        guard let known, (0...known.address.bytes.count * 8).contains(known.prefix) else { return nil }
        return (Length(bytes: known.address.bytes.count, prefix: known.prefix), masked(known.address.bytes, known.prefix))
    }

    private static func masked(_ bytes: [UInt8], _ prefix: Int) -> [UInt8] {
        bytes.enumerated().map { index, byte in
            let kept = min(max(prefix - index * 8, 0), 8)
            return kept == 8 ? byte : byte & ~(UInt8(255) >> kept)
        }
    }
}
