import Foundation

extension UserTrafficHistory {
    /// Destructive aggregation: removes identity (process, destination, rule, ID) of the given connections from
    /// the current state and moves their traffic from process/host/domain/rule series, totals and time buckets
    /// into the anonymous `hidden` key. Verdict counts are not kept for hidden traffic. Only a salted digest of the
    /// ID remains so that later events of the same connection are still aggregated. Returns the number hidden.
    @discardableResult
    public mutating func hide(connectionIDs: [String]) -> Int {
        var n = 0
        for id in connectionIDs {
            guard let conn = connections.removeValue(forKey: id) else { continue }
            n += 1
            let keys = [conn.processKey, conn.hostKey, conn.domainKey, conn.ruleKey].filter { $0 != Self.none }
            for (t, c) in conn.ledger {
                guard let p = place(t) else { continue }
                for k in keys { unbump(p, k, c, spilled: conn.overflowed[t]?[k] ?? Counters()) }
                let anon = Counters(bytesIn: c.bytesIn, bytesOut: c.bytesOut, connections: c.connections)
                if !anon.isZero { bump(p, Self.hiddenKey, anon) }
            }
            if conn.hostKey != Self.none {
                destinations.remove(
                    DestinationTable.Key(process: conn.processKey, host: conn.hostKey), counters: conn.totals, address: conn.address, ruleKey: conn.ruleKey)
            }
            for k in keys {
                if var t = totals[k] {
                    t.subtract(conn.totals)
                    if t.isZero { totals.removeValue(forKey: k) } else { totals[k] = t }
                }
                releaseIfUnused(k)
            }
            totals[Self.hiddenKey, default: Counters()].add(
                Counters(bytesIn: conn.totals.bytesIn, bytesOut: conn.totals.bytesOut, connections: conn.totals.connections))
            if hiddenDigests.count < configuration.maxHiddenDigests {
                hiddenDigests[digest(id)] = conn.closedAt >= 0 ? conn.closedAt : conn.lastSeen
            }
        }
        return n
    }

    /// Hides every stored connection matching the filter.
    @discardableResult
    public mutating func hide(matching filter: ConnectionFilter) -> Int {
        hide(connectionIDs: connections.filter { matches($0.value, filter) }.map(\.key))
    }

    public var hiddenCount: Int { hiddenDigests.count }
}
