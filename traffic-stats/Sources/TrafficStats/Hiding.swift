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
        var hiddenTimes: [DestinationTable.Key: ClosedRange<Int64>] = [:]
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
                let before = hiddenTimes[pair]
                let first = min(before?.lowerBound ?? conn.firstSeen, conn.firstSeen)
                hiddenTimes[pair] = first...max(before?.upperBound ?? first, conn.lastSeen, first)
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
        forget(hiddenTimes)
        // Nothing of a hidden connection stays in memory either.
        stopSharing(hiddenFacts)
        return n
    }

    /// The times of hidden connections, by pair, go from the pairs: they were seen when the rows that are left were. What a pair had before the
    /// rows has no time of its own any more. For that the charts answer, as exactly as they still know.
    private mutating func forget(_ times: [DestinationTable.Key: ClosedRange<Int64>]) {
        guard !times.isEmpty else { return }
        var left: [DestinationTable.Key: (first: Int64, last: Int64, connections: UInt64)] = [:]
        // A connection that has no row any more was seen last before this. Rows go by age and, at the cap, those closed longest ago.
        var beforeTheRows = Int64.max
        for row in connections.values {
            if row.closedAt >= 0 { beforeTheRows = min(beforeTheRows, row.closedAt) }
            let pair = DestinationTable.Key(process: row.processKey, host: row.hostKey)
            guard times[pair] != nil else { continue }
            let known = left[pair] ?? (row.firstSeen, row.lastSeen, 0)
            left[pair] = (min(known.first, row.firstSeen), max(known.last, row.lastSeen), known.connections &+ row.totals.connections)
        }
        let byAge = watermark - configuration.connectionRetentionSeconds
        beforeTheRows = beforeTheRows == .max ? byAge : max(byAge, beforeTheRows)
        for (pair, hidden) in times {
            guard var entry = destinations.entries[pair] else { continue }
            let rows = left[pair]
            if let rows, rows.connections == entry.counters.connections {
                (entry.firstSeen, entry.lastSeen) = (rows.first, rows.last)
            } else {
                let (tellsFirst, tellsLast) = (entry.firstSeen >= hidden.lowerBound, rows == nil && entry.lastSeen <= hidden.upperBound)
                let older = tellsFirst || tellsLast ? seen(pair, before: beforeTheRows) : nil
                if tellsFirst { entry.firstSeen = [older?.first, rows?.first].compactMap { $0 }.min() ?? beforeTheRows }
                if let rows { entry.lastSeen = rows.last } else if tellsLast { entry.lastSeen = max(entry.firstSeen, older?.last ?? entry.firstSeen) }
                entry.firstSeen = min(entry.firstSeen, entry.lastSeen)
            }
            destinations.entries[pair] = entry
        }
    }
    /// The first and the last bucket that began before `end` and in which both the program and the host have traffic.
    private func seen(_ pair: DestinationTable.Key, before end: Int64) -> (first: Int64, last: Int64)? {
        var found: (first: Int64, last: Int64)?
        for (tier, spec) in zip(tiers, configuration.tiers) {
            for (index, bucket) in tier.buckets {
                let start = index * spec.bucketSeconds
                guard start < end, bucket[pair.process] != nil, bucket[pair.host] != nil else { continue }
                found = (min(found?.first ?? start, start), max(found?.last ?? start, start))
            }
        }
        return found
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
