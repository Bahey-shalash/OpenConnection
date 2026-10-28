import Foundation

extension HistoryOperation {
    func encode(into w: inout ByteWriter) {
        switch self {
        case .advance(let t):
            w.u8(1)
            w.iv(t)
        case .ruleMatch(let r, let t, let u):
            if u == 0 {
                w.u8(2)
                w.string(r)
                w.iv(t)
            } else {
                w.u8(3)
                w.string(r)
                w.iv(t)
                w.uv(UInt64(u))
            }
        case .event(let e):
            // Tags 17...19 are the original user-less encoding (user 0); 33...35 carry the user ID. An open event with a helper
            // (`via`) uses 49 (user 0) or 65 (user ID follows) and appends the helper path after the outcome; nothing else
            // ever writes them, so journals of events without a helper are byte-identical to the earlier format.
            let withVia = e.kind == .open && e.via != nil
            if withVia {
                if e.userID == 0 {
                    w.u8(48 + e.kind.rawValue)
                } else {
                    w.u8(64 + e.kind.rawValue)
                    w.uv(UInt64(e.userID))
                }
            } else if e.userID == 0 {
                w.u8(16 + e.kind.rawValue)
            } else {
                w.u8(32 + e.kind.rawValue)
                w.uv(UInt64(e.userID))
            }
            w.iv(e.at)
            w.string(e.connectionID)
            switch e.kind {
            case .open:
                w.string(e.codeIdentity)
                w.optString(e.host)
                w.optString(e.domain)
                w.optString(e.remoteAddress)
                w.u16(e.remotePort)
                w.optString(e.ruleID)
                w.u8(e.outcome.rawValue)
                if let via = e.via { w.string(via) }
            case .data:
                w.uv(e.bytesIn)
                w.uv(e.bytesOut)
            case .close: break
            }
        }
    }

    static func decode(from r: inout ByteReader) throws -> HistoryOperation {
        let tag = try r.u8()
        switch tag {
        case 1: return .advance(to: try r.iv())
        case 2:
            let s = try r.string()
            return .ruleMatch(ruleID: s, at: try r.iv())
        case 3:
            let s = try r.string()
            let t = try r.iv()
            let u = try r.uv()
            guard u <= UInt64(UInt32.max) else { throw TrafficStatsError.corrupt("user id") }
            return .ruleMatch(ruleID: s, at: t, userID: UInt32(u))
        case 17...19, 33...35, 49, 65:
            guard let kind = TrafficEvent.Kind(rawValue: tag & 0x0f) else { throw TrafficStatsError.corrupt("event kind") }
            var user: UInt32 = 0
            if tag >= 33, tag != 49 {
                let u = try r.uv()
                guard u <= UInt64(UInt32.max), u != 0 else { throw TrafficStatsError.corrupt("user id") }
                user = UInt32(u)
            }
            let at = try r.iv()
            let id = try r.string()
            switch kind {
            case .open:
                let ident = try r.string()
                let host = try r.optString()
                let dom = try r.optString()
                let addr = try r.optString()
                let port = try r.u16()
                let rule = try r.optString()
                guard let o = Outcome(rawValue: try r.u8()) else { throw TrafficStatsError.corrupt("outcome") }
                let via = tag >= 49 ? try r.string() : nil
                return .event(
                    .open(
                        at: at, connectionID: id, codeIdentity: ident, host: host, domain: dom, remoteAddress: addr,
                        remotePort: port, ruleID: rule, outcome: o, userID: user, via: via))
            case .data:
                let i = try r.uv()
                return .event(.data(at: at, connectionID: id, bytesIn: i, bytesOut: try r.uv(), userID: user))
            case .close: return .event(.close(at: at, connectionID: id, userID: user))
            }
        default: throw TrafficStatsError.corrupt("operation tag")
        }
    }
}

extension UserTrafficHistory {
    /// Per-user snapshot versions. These share the first-byte space with `TrafficHistory.multiUserSnapshotVersion` (2), which
    /// `TrafficHistory.decodeSnapshot` uses to tell a bare per-user snapshot (only ever version 1 at top level) from a
    /// multi-user container, so the per-user numbers are 1 and 3 and 2 is never used here. Version 3 = version 1 plus
    /// `via` after each connection's outcome; it is written only when some connection has a helper, so snapshots without
    /// one stay byte-identical to version 1 and remain readable by older builds.
    static let snapshotVersion: UInt8 = 1
    static let snapshotVersionWithVia: UInt8 = 3

    func encodeSnapshot() -> [UInt8] {
        var w = ByteWriter(reserve: 1 << 16)
        let withVia = connections.values.contains { $0.via != nil }
        w.u8(withVia ? Self.snapshotVersionWithVia : Self.snapshotVersion)
        w.uv(UInt64(configuration.tiers.count))
        for t in configuration.tiers {
            w.iv(t.bucketSeconds)
            w.iv(t.retentionSeconds)
        }
        w.raw(salt)
        w.iv(watermark)
        w.iv(nextSweep)
        for i in interns {
            w.uv(UInt64(i.names.count))
            for n in i.names { w.string(n) }
        }
        for t in tiers {
            w.iv(t.evictedThrough)
            w.uv(UInt64(t.buckets.count))
            for (b, d) in t.buckets.sorted(by: { $0.key < $1.key }) {
                w.iv(b)
                w.uv(UInt64(d.count))
                for (k, c) in d.sorted(by: { $0.key < $1.key }) {
                    w.uv(UInt64(k))
                    w.counters(c)
                }
            }
        }
        w.uv(UInt64(totals.count))
        for (k, c) in totals.sorted(by: { $0.key < $1.key }) {
            w.uv(UInt64(k))
            w.counters(c)
        }
        w.uv(UInt64(connections.count))
        for (id, c) in connections.sorted(by: { $0.key < $1.key }) {
            w.string(id)
            w.string(c.codeIdentity)
            w.optString(c.host)
            w.optString(c.domain)
            w.optString(c.address)
            w.u16(c.port)
            w.optString(c.ruleID)
            w.u8(c.outcome.rawValue)
            if withVia { w.optString(c.via) }
            w.uv(UInt64(c.processKey))
            w.uv(UInt64(c.hostKey))
            w.uv(UInt64(c.domainKey))
            w.uv(UInt64(c.ruleKey))
            w.iv(c.firstSeen)
            w.iv(c.lastSeen)
            w.iv(c.closedAt)
            w.counters(c.totals)
            w.uv(UInt64(c.ledger.count))
            for (t, l) in c.ledger.sorted(by: { $0.key < $1.key }) {
                w.iv(t)
                w.counters(l)
            }
        }
        w.uv(UInt64(hiddenDigests.count))
        for (d, t) in hiddenDigests.sorted(by: { $0.key.lexicographicallyPrecedes($1.key) }) {
            w.raw([UInt8](d))
            w.iv(t)
        }
        w.uv(UInt64(ruleStats.count))
        for (r, u) in ruleStats.sorted(by: { $0.key < $1.key }) {
            w.string(r)
            w.iv(u.lastMatch)
            w.uv(u.matchCount)
        }
        return w.bytes
    }

    static func decodeSnapshot(_ bytes: [UInt8], configuration: HistoryConfiguration) throws -> UserTrafficHistory {
        var r = ByteReader(bytes)
        let version = try r.u8()
        guard version == snapshotVersion || version == snapshotVersionWithVia else { throw TrafficStatsError.unsupportedVersion }
        let tc = try r.count(minBytes: 2)
        var specs: [TierSpec] = []
        for _ in 0..<tc { specs.append(TierSpec(bucketSeconds: try r.iv(), retentionSeconds: try r.iv())) }
        guard specs == configuration.tiers else { throw TrafficStatsError.configurationMismatch }
        let salt = try r.raw()
        guard salt.count == 16 else { throw TrafficStatsError.corrupt("salt") }
        var h = try UserTrafficHistory(configuration: configuration, salt: salt)
        h.watermark = try r.iv()
        h.nextSweep = try r.iv()
        guard h.watermark >= 0 else { throw TrafficStatsError.corrupt("watermark") }
        for k in 0..<h.interns.count {
            let n = try r.count()
            guard n >= 1, n <= configuration.maxKeysPerKind else { throw TrafficStatsError.corrupt("intern size") }
            var names: [String] = []
            var index: [String: UInt32] = [:]
            var free: [UInt32] = []
            for i in 0..<n {
                let s = try r.string()
                names.append(s)
                if i > 0 {
                    if s.isEmpty {
                        free.append(UInt32(i))
                    } else {
                        guard index.updateValue(UInt32(i), forKey: s) == nil else { throw TrafficStatsError.corrupt("duplicate name") }
                    }
                }
            }
            h.interns[k] = Intern(names: names, index: index, free: free)
        }
        func validKey(_ k: UInt32) -> Bool {
            guard let kind = kindOf(k) else { return false }
            return Int(k & 0x0fff_ffff) < h.interns[Int(kind.rawValue)].names.count
        }
        for i in 0..<h.tiers.count {
            h.tiers[i].evictedThrough = try r.iv()
            let nb = try r.count(minBytes: 2)
            guard nb <= 200_000 else { throw TrafficStatsError.corrupt("bucket count") }
            for _ in 0..<nb {
                let b = try r.iv()
                let ne = try r.count(minBytes: 6)
                guard b >= 0, ne <= configuration.maxKeysPerBucket else { throw TrafficStatsError.corrupt("bucket") }
                var d: [UInt32: Counters] = [:]
                d.reserveCapacity(ne)
                for _ in 0..<ne {
                    let k = try r.uv()
                    guard k <= UInt64(UInt32.max), validKey(UInt32(k)) else { throw TrafficStatsError.corrupt("bucket key") }
                    d[UInt32(k)] = try r.counters()
                }
                h.tiers[i].buckets[b] = d
            }
        }
        let nt = try r.count(minBytes: 6)
        for _ in 0..<nt {
            let k = try r.uv()
            guard k <= UInt64(UInt32.max), validKey(UInt32(k)) else { throw TrafficStatsError.corrupt("total key") }
            h.totals[UInt32(k)] = try r.counters()
        }
        let nc = try r.count(minBytes: 20)
        guard nc <= configuration.maxConnections else { throw TrafficStatsError.corrupt("connection count") }
        func optKey(_ v: UInt64) throws -> UInt32 {
            if v == UInt64(none) { return none }
            guard v <= UInt64(UInt32.max), validKey(UInt32(v)) else { throw TrafficStatsError.corrupt("connection key") }
            return UInt32(v)
        }
        for _ in 0..<nc {
            let id = try r.string()
            let ident = try r.string()
            let host = try r.optString()
            let dom = try r.optString()
            let addr = try r.optString()
            let port = try r.u16()
            let rule = try r.optString()
            guard let o = Outcome(rawValue: try r.u8()) else { throw TrafficStatsError.corrupt("outcome") }
            let via = version == snapshotVersionWithVia ? try r.optString() : nil
            guard Self.fits(via) else { throw TrafficStatsError.corrupt("via") }
            let pk = try optKey(try r.uv())
            let hk = try optKey(try r.uv())
            let dk = try optKey(try r.uv())
            let rk = try optKey(try r.uv())
            guard pk != none else { throw TrafficStatsError.corrupt("process key") }
            let fs = try r.iv()
            let ls = try r.iv()
            let ca = try r.iv()
            let tot = try r.counters()
            let nl = try r.count(minBytes: 6)
            var ledger: [Int64: Counters] = [:]
            for _ in 0..<nl {
                let t = try r.iv()
                ledger[t] = try r.counters()
            }
            guard
                h.connections.updateValue(
                    Conn(
                        codeIdentity: ident, host: host, domain: dom, address: addr, port: port, ruleID: rule,
                        outcome: o, processKey: pk, hostKey: hk, domainKey: dk, ruleKey: rk, firstSeen: fs, lastSeen: ls, closedAt: ca,
                        totals: tot, ledger: ledger, via: via), forKey: id) == nil
            else { throw TrafficStatsError.corrupt("duplicate connection") }
        }
        let nh = try r.count(minBytes: 3)
        guard nh <= configuration.maxHiddenDigests else { throw TrafficStatsError.corrupt("hidden count") }
        for _ in 0..<nh {
            let d = try r.raw()
            guard d.count == 16 else { throw TrafficStatsError.corrupt("digest") }
            h.hiddenDigests[Data(d)] = try r.iv()
        }
        let nr = try r.count(minBytes: 3)
        guard nr <= configuration.maxRules else { throw TrafficStatsError.corrupt("rule count") }
        for _ in 0..<nr {
            let id = try r.string()
            let last = try r.iv()
            h.ruleStats[id] = RuleUsage(lastMatch: last, matchCount: try r.uv())
        }
        guard r.atEnd else { throw TrafficStatsError.corrupt("trailing bytes") }
        return h
    }
}
