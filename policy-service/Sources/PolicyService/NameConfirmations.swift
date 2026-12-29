import Foundation

/// Which names were seen to lead to which addresses, in the answers to any program.
///
/// macOS answers most lookups from a cache all programs share, so the program that connects is rarely the one whose lookup was observed.
/// It also keeps an alias (CNAME) and the address behind it apart: it looks up only the part that expired, and some resolvers answer with
/// the alias alone. The alias and the address then arrive in different answers, and only together say where the name leads.
struct NameConfirmations {
    /// How long an answer counts: as long as macOS may keep using it, which is the cap on a DNS lifetime (`DNSHostnameCache`).
    static let lifetime: TimeInterval = 86_400
    /// The most entries kept of each kind.
    static let maximumEntries = 16_384
    /// The most aliases followed from one name, as in one answer.
    static let maximumAliases = 16

    private struct Place: Hashable { let name: String, address: String }
    private struct Alias { let target: String, seen: Date }
    private var places: [Place: Date] = [:]
    private var aliases: [String: Alias] = [:]

    /// Takes in one answer: the queried name, the aliases it led through in order, and the addresses of the last one (none when the
    /// resolver gave only the aliases).
    mutating func record(chain: [String], addresses: Set<String>, at now: Date) {
        for (name, target) in zip(chain, chain.dropFirst()) { aliases[name] = Alias(target: target, seen: now) }
        // The queried name keeps its own link too: a site that rotates between aliases stays confirmed for the addresses it gave before.
        for name in Set([chain.first, chain.last].compactMap { $0 }) {
            for address in addresses { places[Place(name: name, address: address)] = now }
        }
        Self.makeRoom(in: &places) { $0 }
        Self.makeRoom(in: &aliases, seen: \.seen)
    }

    /// Whether `name` was seen to lead to `address`, directly or through its aliases.
    func confirms(_ name: String, at address: String, now: Date) -> Bool {
        var name = name
        for _ in 0...Self.maximumAliases {
            if let seen = places[Place(name: name, address: address)], isCurrent(seen, now) { return true }
            guard let alias = aliases[name], isCurrent(alias.seen, now) else { return false }
            name = alias.target
        }
        return false
    }

    private func isCurrent(_ seen: Date, _ now: Date) -> Bool { now.timeIntervalSince(seen) < Self.lifetime }

    /// Makes room for a quarter at once, the oldest first, so a full table is not sorted for every answer.
    private static func makeRoom<Key, Value>(in table: inout [Key: Value], seen: (Value) -> Date) {
        guard table.count > maximumEntries else { return }
        let oldest = table.sorted { seen($0.value) < seen($1.value) }.prefix(table.count - maximumEntries * 3 / 4)
        for (key, _) in oldest { table.removeValue(forKey: key) }
    }
}
