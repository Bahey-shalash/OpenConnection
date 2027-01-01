import Foundation

extension UserTrafficHistory {
    /// Destructive aggregation: removes identity (process, destination, rule, ID) of the given connections from
    /// the current state and moves their traffic from process/host/domain/rule series, totals and time buckets
    /// into the anonymous `hidden` key. Verdict counts are not kept for hidden traffic. Only a salted digest of the
    /// ID remains so that later events of the same connection are still aggregated. Returns the number hidden.
    @discardableResult
    public mutating func hide(connectionIDs: [String]) -> Int {
        var n = 0
        var emptyPairs = Set<DestinationTable.Key>()
        var touchedPairs = Set<DestinationTable.Key>()
        var emptyKeys = Set<UInt32>()
        var hiddenFacts = Set<RowFacts>()
        for id in connectionIDs {
            guard let conn = connections.removeValue(forKey: id) else { continue }
            n += 1
            hiddenFacts.insert(conn.facts)
            let keys = [conn.processKey, conn.hostKey, conn.domainKey, conn.ruleKey].filter { $0 != Self.none }
            for (t, c) in conn.ledger {
                guard let p = bucket(holding: keys, at: t) else { continue }
                for k in keys { unbump(p, k, c, spilled: conn.overflowed[t]?[k] ?? Counters()) }
                let anon = Counters(bytesIn: c.bytesIn, bytesOut: c.bytesOut, connections: c.connections)
                if !anon.isZero { bump(p, Self.hiddenKey, anon) }
            }
            if conn.hostKey != Self.none {
                let pair = DestinationTable.Key(process: conn.processKey, host: conn.hostKey)
                touchedPairs.insert(pair)
                if destinations.subtract(pair, counters: conn.totals, address: conn.address, ruleKey: conn.ruleKey) { emptyPairs.insert(pair) }
            }
            for k in keys {
                totals[k]?.subtract(conn.totals)
                if totals[k]?.isZero ?? true { emptyKeys.insert(k) }
            }
            totals[Self.hiddenKey, default: Counters()].add(
                Counters(bytesIn: conn.totals.bytesIn, bytesOut: conn.totals.bytesOut, connections: conn.totals.connections))
            makeRoomForHiddenDigest()
            hiddenDigests[digest(id)] = conn.closedAt >= 0 ? conn.closedAt : conn.lastSeen
        }
        forget(pairs: emptyPairs, keys: emptyKeys)
        forgetTimes(of: touchedPairs)
        // Nothing of a hidden connection stays in memory either.
        stopSharing(hiddenFacts)
        return n
    }

    /// These pairs were seen when the rows that are left were, and not when a hidden connection was. A pair may be older than the rows: it keeps
    /// its first time then, and both when no row of it is left.
    private mutating func forgetTimes(of pairs: Set<DestinationTable.Key>) {
        guard !pairs.isEmpty else { return }
        var left: [DestinationTable.Key: (first: Int64, last: Int64, connections: UInt64)] = [:]
        for row in connections.values {
            let pair = DestinationTable.Key(process: row.processKey, host: row.hostKey)
            guard pairs.contains(pair) else { continue }
            let known = left[pair] ?? (row.firstSeen, row.lastSeen, 0)
            left[pair] = (min(known.first, row.firstSeen), max(known.last, row.lastSeen), known.connections &+ row.totals.connections)
        }
        for (pair, times) in left {
            destinations.entries[pair]?.lastSeen = times.last
            if destinations.entries[pair]?.counters.connections == times.connections { destinations.entries[pair]?.firstSeen = times.first }
        }
    }

    /// Forgets the names and pairs that hold no traffic any more. A row that counts no connection keeps its own all the same: it was
    /// counted before an erase, goes on, and a slot it still uses must not go to another name.
    private mutating func forget(pairs: Set<DestinationTable.Key>, keys: Set<UInt32>) {
        guard !pairs.isEmpty || !keys.isEmpty else { return }
        var (pairs, keys) = (pairs, keys)
        for index in connections.indices where connections.values[index].totals.connections == 0 {
            let row = connections.values[index].facts
            pairs.remove(DestinationTable.Key(process: row.processKey, host: row.hostKey))
            for key in [row.processKey, row.hostKey, row.domainKey, row.ruleKey] { keys.remove(key) }
        }
        for pair in pairs { destinations.entries.removeValue(forKey: pair) }
        // In order, so that the same names get the same slots each time.
        for key in keys.sorted() {
            totals.removeValue(forKey: key)
            releaseIfUnused(key)
        }
    }

    /// Hides every stored connection matching the filter.
    @discardableResult
    public mutating func hide(matching filter: ConnectionFilter) -> Int {
        hide(connectionIDs: connections.filter { matches($0.value, filter) }.map(\.key))
    }

    public var hiddenCount: Int { hiddenDigests.count }

    /// The digests touched longest ago go, not the one of the connection being hidden: without its digest that one loses its later
    /// traffic and comes back with its names at the next open. A tenth at a time, so a full table is not sorted for every connection.
    private mutating func makeRoomForHiddenDigest() {
        guard hiddenDigests.count >= configuration.maxHiddenDigests else { return }
        let oldestFirst = hiddenDigests.sorted { $0.value != $1.value ? $0.value < $1.value : $0.key.lexicographicallyPrecedes($1.key) }
        for (digest, _) in oldestFirst.prefix(max(1, configuration.maxHiddenDigests / 10)) { hiddenDigests.removeValue(forKey: digest) }
    }
}

extension TrafficHistory {
    /// Those of `ids` that have a row in the partitions of `scope`, each once.
    public func connectionIDs(among ids: [String], scope: UserScope) -> [String] {
        let rows = users.filter(scope.contains).compactMap { partitions[$0]?.connections }
        return Set(ids).filter { id in rows.contains { $0.index(forKey: id) != nil } }
    }
    /// Every program that a connection or a total of any user names.
    public var programs: Set<String> {
        partitions.values.reduce(into: []) { found, user in
            found.formUnion(user.interns[Int(CounterKind.process.rawValue)].index.keys)
            // A full table has no slot for a new name, but the connection keeps it.
            for connection in user.connections.values { found.insert(connection.codeIdentity) }
        }
    }
}
