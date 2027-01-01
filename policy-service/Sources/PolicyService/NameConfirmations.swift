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
    /// How often answers past their day are thrown out, so one is held at most this much longer than it counts.
    static let sweepInterval: TimeInterval = 3_600

    private struct Place: Hashable { let name: String, address: String }
    private struct Alias { let target: String, seen: Date }
    private var places: [Place: Date] = [:]
    private var aliases: [String: Alias] = [:]
    /// The same two tables read backwards: the names of an address, and the names an alias target stands behind.
    private var namesByAddress: [String: Set<String>] = [:]
    private var sourcesByTarget: [String: Set<String>] = [:]
    /// The most names given for one address.
    static let maximumNames = 32
    private var swept = Date.distantPast
    /// How many answers are held, of both kinds, whether or not they still count.
    var held: (places: Int, aliases: Int) { (places.count, aliases.count) }

    /// Takes in one answer: the queried name, the aliases it led through in order, and the addresses of the last one (none when the
    /// resolver gave only the aliases). One that is told again after a restart does not replace what a newer one said.
    mutating func record(chain: [String], addresses: Set<String>, at now: Date, isRetold: Bool = false) {
        for (name, target) in zip(chain, chain.dropFirst()) {
            if isRetold, let known = aliases[name], known.seen > now { continue }
            if let old = aliases[name]?.target, old != target { Self.remove(name, under: old, from: &sourcesByTarget) }
            aliases[name] = Alias(target: target, seen: now)
            sourcesByTarget[target, default: []].insert(name)
        }
        // The queried name keeps its own link too: a site that rotates between aliases stays confirmed for the addresses it gave before.
        for name in Set([chain.first, chain.last].compactMap { $0 }) {
            for address in addresses {
                let place = Place(name: name, address: address)
                if isRetold, let known = places[place], known > now { continue }
                places[place] = now
                namesByAddress[address, default: []].insert(name)
            }
        }
        // Old answers go before a full table is looked at, so none that still counts makes room for one that does not.
        let sinceSweep = now.timeIntervalSince(swept)
        // An answer told again is dated in the past, which only delays the next sweep. A clock set back by more than a day starts over.
        if sinceSweep >= Self.sweepInterval || sinceSweep < -Self.lifetime || places.count > Self.maximumEntries || aliases.count > Self.maximumEntries {
            dropExpired(at: now)
        }
        for place in Self.makeRoom(in: &places, seen: { $0 }) { Self.remove(place.key.name, under: place.key.address, from: &namesByAddress) }
        for alias in Self.makeRoom(in: &aliases, seen: \.seen) { Self.remove(alias.key, under: alias.value.target, from: &sourcesByTarget) }
    }

    /// The names programs asked for that lead to `address`, directly or through aliases, latest first and at most `maximumNames`. An alias
    /// target is left out when the name before it is known, because nobody asked for the target.
    func names(at address: String, now: Date) -> [String] {
        var found: [String: Date] = [:]
        var reached = Set<String>()
        var next = (namesByAddress[address] ?? []).compactMap { name in places[Place(name: name, address: address)].map { (name, $0) } }
        for _ in 0...Self.maximumAliases where !next.isEmpty {
            var behind: [(String, Date)] = []
            for (name, seen) in next where Self.isCurrent(seen, now) && reached.insert(name).inserted {
                let sources = (sourcesByTarget[name] ?? []).compactMap { source in aliases[source].map { (source, $0.seen) } }
                    .filter { Self.isCurrent($0.1, now) }
                if sources.isEmpty { found[name] = seen } else { behind += sources }
            }
            next = behind
        }
        return found.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(Self.maximumNames).map(\.key)
    }

    /// Whether `name` was seen to lead to `address`, directly or through its aliases.
    func confirms(_ name: String, at address: String, now: Date) -> Bool {
        var name = name
        for _ in 0...Self.maximumAliases {
            if let seen = places[Place(name: name, address: address)], Self.isCurrent(seen, now) { return true }
            guard let alias = aliases[name], Self.isCurrent(alias.seen, now) else { return false }
            name = alias.target
        }
        return false
    }

    /// Forgets what counts no longer at `now`. The tables are built anew, because a dictionary keeps its room for what it has held.
    private mutating func dropExpired(at now: Date) {
        swept = now
        let places = self.places.filter { Self.isCurrent($0.value, now) }
        if places.count < self.places.count {
            self.places = places
            namesByAddress = [:]
            for place in places.keys { namesByAddress[place.address, default: []].insert(place.name) }
        }
        let aliases = self.aliases.filter { Self.isCurrent($0.value.seen, now) }
        if aliases.count < self.aliases.count {
            self.aliases = aliases
            sourcesByTarget = [:]
            for (name, alias) in aliases { sourcesByTarget[alias.target, default: []].insert(name) }
        }
    }

    /// Whether an answer still counts. One more than a day ahead does not: it was seen before the clock was set back, so nobody
    /// knows how old it is.
    static func isCurrent(_ seen: Date, _ now: Date) -> Bool { abs(now.timeIntervalSince(seen)) < lifetime }

    /// Makes room for a quarter at once, the oldest first, so a full table is not sorted for every answer.
    /// Returns what went.
    private static func makeRoom<Key, Value>(in table: inout [Key: Value], seen: (Value) -> Date) -> [(key: Key, value: Value)] {
        guard table.count > maximumEntries else { return [] }
        let oldest = table.sorted { seen($0.value) < seen($1.value) }.prefix(table.count - maximumEntries * 3 / 4)
        for (key, _) in oldest { table.removeValue(forKey: key) }
        return Array(oldest)
    }
    private static func remove(_ name: String, under key: String, from index: inout [String: Set<String>]) {
        index[key]?.remove(name)
        if index[key]?.isEmpty == true { index.removeValue(forKey: key) }
    }
}
