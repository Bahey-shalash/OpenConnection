import Foundation

// The sections of the per-user snapshot, each with its writer and reader side by side (SRP-MON-04). The key tables, the tiers and
// the destination table keep theirs with their types.

extension UserTrafficHistory {
    /// The tier list: bucket size and retention per tier, and from version 4 on the key cap (0 for none) and a flags byte
    /// (bit 0: folds swept names). A forever tier has retention 0.
    static func encodeTiers(_ tiers: [TierSpec], format: SnapshotFormat, into w: inout ByteWriter) {
        w.uv(UInt64(tiers.count))
        for t in tiers {
            w.iv(t.bucketSeconds)
            w.iv(t.retentionSeconds)
            guard format.isCurrent else { continue }
            w.uv(UInt64(t.bucketKeyCap ?? 0))
            w.u8(t.foldsSweptNames ? 1 : 0)
        }
    }

    /// Reads the tier list and returns how many tiers the snapshot holds. It must be the configuration's, except that a version 1
    /// or 3 snapshot of the four tiers of 3 days loads into a configuration that adds tiers after them.
    static func decodeTiers(from r: inout ByteReader, format: SnapshotFormat, configuration: HistoryConfiguration) throws -> Int {
        let tc = try r.count(minBytes: 2)
        var specs: [TierSpec] = []
        for _ in 0..<tc {
            let bucket = try r.iv()
            let retention = try r.iv()
            guard format.isCurrent else {
                specs.append(TierSpec(bucketSeconds: bucket, retentionSeconds: retention))
                continue
            }
            let cap = try r.uv()
            let flags = try r.u8()
            guard cap < 1 << 31, flags <= 1 else { throw TrafficStatsError.corrupt("tier") }
            var spec =
                retention == 0
                ? TierSpec.forever(bucketSeconds: bucket, foldsSweptNames: flags == 1)
                : TierSpec(bucketSeconds: bucket, retentionSeconds: retention, foldsSweptNames: flags == 1)
            spec.bucketKeyCap = cap == 0 ? nil : Int(cap)
            specs.append(spec)
        }
        if specs == configuration.tiers { return specs.count }
        guard !format.isCurrent, specs == HistoryConfiguration.threeDayTiers, configuration.tiers.starts(with: specs) else {
            throw TrafficStatsError.configurationMismatch
        }
        return specs.count
    }

    static func encodeTotals(_ totals: [UInt32: Counters], into w: inout ByteWriter) {
        w.uv(UInt64(totals.count))
        for (k, c) in totals.sorted(by: { $0.key < $1.key }) {
            w.uv(UInt64(k))
            w.counters(c)
        }
    }

    static func decodeTotals(from r: inout ByteReader, validKey: (UInt32) -> Bool) throws -> [UInt32: Counters] {
        var totals: [UInt32: Counters] = [:]
        let nt = try r.count(minBytes: 6)
        for _ in 0..<nt {
            let k = try r.uv()
            guard k <= UInt64(UInt32.max), validKey(UInt32(k)) else { throw TrafficStatsError.corrupt("total key") }
            totals[UInt32(k)] = try r.counters()
        }
        return totals
    }

    static func encodeHiddenDigests(_ digests: [Data: Int64], into w: inout ByteWriter) {
        w.uv(UInt64(digests.count))
        for (d, t) in digests.sorted(by: { $0.key.lexicographicallyPrecedes($1.key) }) {
            w.raw([UInt8](d))
            w.iv(t)
        }
    }

    static func decodeHiddenDigests(from r: inout ByteReader, limit: Int) throws -> [Data: Int64] {
        var digests: [Data: Int64] = [:]
        let nh = try r.count(minBytes: 3)
        guard nh <= limit else { throw TrafficStatsError.corrupt("hidden count") }
        for _ in 0..<nh {
            let d = try r.raw()
            guard d.count == 16 else { throw TrafficStatsError.corrupt("digest") }
            digests[Data(d)] = try r.iv()
        }
        return digests
    }

    static func encodeRuleUsage(_ usage: [String: RuleUsage], into w: inout ByteWriter) {
        w.uv(UInt64(usage.count))
        for (r, u) in usage.sorted(by: { $0.key < $1.key }) {
            w.string(r)
            w.iv(u.lastMatch)
            w.uv(u.matchCount)
        }
    }

    static func decodeRuleUsage(from r: inout ByteReader, limit: Int) throws -> [String: RuleUsage] {
        var usage: [String: RuleUsage] = [:]
        let nr = try r.count(minBytes: 3)
        guard nr <= limit else { throw TrafficStatsError.corrupt("rule count") }
        for _ in 0..<nr {
            let id = try r.string()
            let last = try r.iv()
            usage[id] = RuleUsage(lastMatch: last, matchCount: try r.uv())
        }
        return usage
    }
}

extension UserTrafficHistory.Conn {
    /// One row: identity, keys, times, totals and ledger; `via` from version 3, and from version 4 the overflow shares, the detail
    /// and the report state.
    func encode(id: String, format: SnapshotFormat, into w: inout ByteWriter) {
        w.string(id)
        w.string(codeIdentity)
        w.optString(host)
        w.optString(domain)
        w.optString(address)
        w.u16(port)
        w.optString(ruleID)
        w.u8(outcome.rawValue)
        if format.hasVia { w.optString(via) }
        for k in [processKey, hostKey, domainKey, ruleKey] { w.uv(UInt64(k)) }
        w.iv(firstSeen)
        w.iv(lastSeen)
        w.iv(closedAt)
        w.counters(totals)
        w.uv(UInt64(ledger.count))
        for (t, l) in ledger.sorted(by: { $0.key < $1.key }) {
            w.iv(t)
            w.counters(l)
        }
        guard format.isCurrent else { return }
        w.uv(UInt64(overflowed.count))
        for (t, shares) in overflowed.sorted(by: { $0.key < $1.key }) {
            w.iv(t)
            UserTrafficHistory.encodeTotals(shares, into: &w)
        }
        w.u8(detail == nil ? 0 : 1)
        detail?.encode(into: &w)
        w.u8(report == nil ? 0 : 1)
        report?.encode(into: &w)
    }

    /// Reads one row, sharing its texts and facts through `shared`. `key` checks a counter key; `none` is allowed where a row may lack
    /// the key.
    static func decode(
        from r: inout ByteReader, format: SnapshotFormat, shared: inout SharedValues, key: (UInt64, Bool) throws -> UInt32
    ) throws -> (String, Self) {
        let id = try r.string()
        let ident = shared.string(try r.string())
        let host = shared.string(try r.optString())
        let dom = shared.string(try r.optString())
        let addr = shared.string(try r.optString())
        let port = try r.u16()
        let rule = shared.string(try r.optString())
        guard let o = Outcome(rawValue: try r.u8()) else { throw TrafficStatsError.corrupt("outcome") }
        let via = shared.string(format.hasVia ? try r.optString() : nil)
        guard UserTrafficHistory.fits(via) else { throw TrafficStatsError.corrupt("via") }
        let pk = try key(try r.uv(), true)
        let hk = try key(try r.uv(), true)
        let dk = try key(try r.uv(), true)
        let rk = try key(try r.uv(), true)
        guard pk != UserTrafficHistory.none else { throw TrafficStatsError.corrupt("process key") }
        let fs = try r.iv()
        let ls = try r.iv()
        let ca = try r.iv()
        let tot = try r.counters()
        let nl = try r.count(minBytes: 6)
        var ledger = CounterMap<Int64>()
        ledger.reserveCapacity(nl)
        for _ in 0..<nl {
            let t = try r.iv()
            ledger[t] = try r.counters()
        }
        var conn = Self(
            codeIdentity: ident, host: host, domain: dom, address: addr, port: port, ruleID: rule, outcome: o, processKey: pk, hostKey: hk,
            domainKey: dk, ruleKey: rk, firstSeen: fs, lastSeen: ls, closedAt: ca, totals: tot, ledger: ledger, via: via)
        guard format.isCurrent else {
            conn.facts = shared.row(conn.facts)
            return (id, conn)
        }
        let no = try r.count(minBytes: 2)
        for _ in 0..<no {
            let t = try r.iv()
            conn.overflowed[t] = try UserTrafficHistory.decodeTotals(from: &r) { (try? key(UInt64($0), false)) != nil }
        }
        if try r.flag() { conn.detail = shared.detail(try ConnectionDetail.decode(from: &r)) }
        if try r.flag() { conn.report = try ReportState.decode(from: &r) }
        conn.facts = shared.row(conn.facts)
        return (id, conn)
    }
}
