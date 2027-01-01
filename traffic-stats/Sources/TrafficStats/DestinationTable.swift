import Foundation

/// Which program talked to which server, kept for good (history-store-design.md, section 2 D): one entry per (process key, host
/// key) with first and last seen, the counters and the last rule and address. It is the record a blocklist is built from and what
/// the all-time map and list read. At its cap the least recently seen tenth leaves; their counters stay in the time buckets and
/// the totals, only the pairing is lost.
struct DestinationTable: Sendable, Equatable {
    struct Key: Hashable, Sendable, Comparable {
        var process: UInt32
        var host: UInt32
        static func < (a: Key, b: Key) -> Bool { (a.process, a.host) < (b.process, b.host) }
    }
    struct Entry: Sendable, Equatable {
        var firstSeen: Int64
        var lastSeen: Int64
        var counters: Counters
        /// The rule key of the latest connection, or `UserTrafficHistory.none`.
        var ruleKey: UInt32
        /// The remote address of the latest connection that had one, for the map.
        var address: String?
    }

    var entries: [Key: Entry] = [:]
    /// Pairs dropped at the cap since the store began.
    var evicted: UInt64 = 0

    var isEmpty: Bool { entries.isEmpty && evicted == 0 }

    /// A connection opened: counts it under its pair, making room at the cap first.
    mutating func recordOpen(_ key: Key, at: Int64, counters: Counters, ruleKey: UInt32, address: String?, limit: Int) {
        if var entry = entries[key] {
            entry.firstSeen = min(entry.firstSeen, at)
            entry.lastSeen = max(entry.lastSeen, at)
            entry.counters.add(counters)
            entry.ruleKey = ruleKey
            if let address { entry.address = address }
            entries[key] = entry
            return
        }
        if entries.count >= limit { evictLeastRecent(max(1, limit / 10)) }
        entries[key] = Entry(firstSeen: at, lastSeen: at, counters: counters, ruleKey: ruleKey, address: address)
    }

    /// Bytes of a connection of the pair.
    mutating func recordData(_ key: Key, counters: Counters) { entries[key]?.counters.add(counters) }

    /// A connection of the pair was seen: it opened again, reported or ended.
    mutating func noteSeen(_ key: Key, at: Int64) {
        guard let known = entries[key]?.lastSeen, known < at else { return }
        entries[key]?.lastSeen = at
    }

    /// Takes a hidden connection's share out of its pair. Its address and rule go when they were the hidden connection's, so nothing of the
    /// hidden connection stays here. The rule's name slot may be freed and given to another rule, so the pair must not go on pointing at it.
    /// - Returns: whether the pair counts no connection any more. It goes then, unless a row that was counted before still belongs to it.
    mutating func subtract(_ key: Key, counters: Counters, address: String?, ruleKey: UInt32) -> Bool {
        guard var entry = entries[key] else { return false }
        entry.counters.subtract(counters)
        if address != nil, entry.address == address { entry.address = nil }
        if entry.ruleKey == ruleKey { entry.ruleKey = UserTrafficHistory.none }
        entries[key] = entry
        return entry.counters.connections == 0
    }

    private mutating func evictLeastRecent(_ count: Int) {
        let oldest = entries.sorted { ($0.value.lastSeen, $0.key) < ($1.value.lastSeen, $1.key) }.prefix(count)
        for (key, _) in oldest { entries.removeValue(forKey: key) }
        evicted &+= UInt64(oldest.count)
    }

    /// Drops pairs least recently seen first, the order of the cap, until `count` of the keys in `names` appear in no pair any more,
    /// for the name sweep. The dropped pairs are counted as evicted. Returns the keys of `names` that are free now.
    mutating func release(_ count: Int, of names: Set<UInt32>) -> Set<UInt32> {
        var uses: [UInt32: Int] = [:]
        func keys(_ key: Key, _ entry: Entry) -> [UInt32] { [key.process, key.host, entry.ruleKey].filter { names.contains($0) } }
        for (key, entry) in entries { for k in keys(key, entry) { uses[k, default: 0] += 1 } }
        var freed = Set<UInt32>()
        for (key, entry) in entries.sorted(by: { ($0.value.lastSeen, $0.key) < ($1.value.lastSeen, $1.key) }) {
            guard freed.count < count else { break }
            entries.removeValue(forKey: key)
            evicted &+= 1
            for k in keys(key, entry) {
                uses[k, default: 1] -= 1
                if uses[k] == 0 { freed.insert(k) }
            }
        }
        return freed
    }

    /// Adds every key the table refers to (process, host and rule) to `keys`.
    func collectKeys(into keys: inout Set<UInt32>) {
        for (key, entry) in entries {
            keys.insert(key.process)
            keys.insert(key.host)
            if entry.ruleKey != UserTrafficHistory.none { keys.insert(entry.ruleKey) }
        }
    }

    // MARK: Snapshot section

    func encode(into w: inout ByteWriter) {
        w.uv(evicted)
        w.uv(UInt64(entries.count))
        for (key, entry) in entries.sorted(by: { $0.key < $1.key }) {
            w.uv(UInt64(key.process))
            w.uv(UInt64(key.host))
            w.iv(entry.firstSeen)
            w.iv(entry.lastSeen)
            w.counters(entry.counters)
            w.uv(UInt64(entry.ruleKey))
            w.optString(entry.address)
        }
    }

    /// Reads the table; `key` checks a counter key (nil is "no rule" only where allowed).
    static func decode(from r: inout ByteReader, limit: Int, key: (UInt64, Bool) throws -> UInt32) throws -> DestinationTable {
        var table = DestinationTable()
        table.evicted = try r.uv()
        let n = try r.count(minBytes: 12)
        guard n <= limit else { throw TrafficStatsError.corrupt("destination count") }
        for _ in 0..<n {
            let k = Key(process: try key(try r.uv(), false), host: try key(try r.uv(), false))
            let first = try r.iv()
            let last = try r.iv()
            let counters = try r.counters()
            let rule = try key(try r.uv(), true)
            let address = try r.optString()
            guard
                table.entries.updateValue(
                    Entry(firstSeen: first, lastSeen: last, counters: counters, ruleKey: rule, address: address), forKey: k) == nil
            else { throw TrafficStatsError.corrupt("duplicate destination") }
        }
        return table
    }
}
