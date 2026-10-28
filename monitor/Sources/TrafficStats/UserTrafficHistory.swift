import Foundation
import CryptoKit

@inline(__always) func floorDiv(_ a: Int64, _ b: Int64) -> Int64 {
    let q = a / b
    return (a % b != 0 && (a < 0) != (b < 0)) ? q - 1 : q
}

/// Multi-resolution traffic history. A value type: the persistence actor owns the live copy and hands out
/// immutable copies for queries.
///
/// Storage model (our design; the vendor file names only suggest tier sizes):
/// every sample lives in exactly one tier. New data lands in the finest tier whose retention still covers it.
/// When a bucket's whole interval is older than its tier's retention it is folded into the next coarser
/// tier (roll-up), and dropped when it ages out of the last tier. Totals therefore never double count.
struct UserTrafficHistory: Sendable {
    static let none = UInt32.max
    /// Year 3000; larger timestamps are rejected so bucket arithmetic cannot overflow.
    static let maxTime: Int64 = 32_503_680_000
    static let ledgerCompactionThreshold = 512
    static let sweepInterval: Int64 = 600

    struct Tier: Sendable {
        var buckets: [Int64: [UInt32: Counters]] = [:]
        var evictedThrough: Int64 = .min
    }
    struct Intern: Sendable {
        var names: [String]
        var index: [String: UInt32] = [:]
        /// Slots whose name was released by `hide`; reused before the table grows.
        var free: [UInt32] = []
    }
    struct Conn: Sendable {
        var codeIdentity: String
        var host: String?, domain: String?, address: String?
        var port: UInt16
        var ruleID: String?
        var outcome: Outcome
        var processKey: UInt32, hostKey: UInt32, domainKey: UInt32, ruleKey: UInt32
        var firstSeen: Int64, lastSeen: Int64, closedAt: Int64
        var totals: Counters
        /// Contribution per time slot, kept so `hide` can subtract exactly what this connection added.
        var ledger: [Int64: Counters]
        /// Per ledger slot and key, the part of the contribution that went to the kind's "(other)" key because the bucket was full
        /// (BUG-MON-05). Kept in memory only (empty in practice, not part of the snapshot): after a restore `hide` looks at the key itself.
        var overflowed: [Int64: [UInt32: Counters]] = [:]
        /// Helper that opened the socket for `codeIdentity`; metadata only, not a counter key.
        var via: String? = nil
    }

    public let configuration: HistoryConfiguration
    var salt: [UInt8]
    var watermark: Int64 = 0
    var nextSweep: Int64 = 0
    var interns: [Intern]
    var tiers: [Tier]
    var totals: [UInt32: Counters] = [:]
    var connections: [String: Conn] = [:]
    var hiddenDigests: [Data: Int64] = [:]
    var ruleStats: [String: RuleUsage] = [:]

    public init(configuration: HistoryConfiguration = HistoryConfiguration(), salt: [UInt8]? = nil) throws {
        try configuration.validate()
        self.configuration = configuration
        self.salt = salt ?? (0..<16).map { _ in UInt8.random(in: 0...255) }
        tiers = Array(repeating: Tier(), count: configuration.tiers.count)
        interns = CounterKind.allCases.map { k in
            switch k {
            case .all: return Intern(names: ["All traffic"])
            case .hidden: return Intern(names: ["Hidden Connections"])
            default: return Intern(names: ["(other)"])
            }
        }
    }

    // MARK: Keys

    @inline(__always) static func key(_ kind: CounterKind, _ idx: UInt32) -> UInt32 { kind.rawValue << 28 | idx }
    @inline(__always) static func kindOf(_ key: UInt32) -> CounterKind? { CounterKind(rawValue: key >> 28) }
    static let allKey = key(.all, 0)
    static let hiddenKey = key(.hidden, 0)

    mutating func intern(_ kind: CounterKind, _ name: String) -> UInt32 {
        let k = Int(kind.rawValue)
        if let i = interns[k].index[name] { return Self.key(kind, i) }
        if let i = interns[k].free.popLast() {
            interns[k].names[Int(i)] = name
            interns[k].index[name] = i
            return Self.key(kind, i)
        }
        guard interns[k].names.count < configuration.maxKeysPerKind else { return Self.key(kind, 0) }
        let i = UInt32(interns[k].names.count)
        interns[k].names.append(name)
        interns[k].index[name] = i
        return Self.key(kind, i)
    }
    /// Forgets a name nothing refers to any more, so hidden identities do not linger in the key tables.
    mutating func releaseIfUnused(_ key: UInt32) {
        guard totals[key] == nil, let kind = Self.kindOf(key), kind != .all, kind != .hidden else { return }
        let i = Int(key & 0x0fff_ffff)
        guard i > 0, i < interns[Int(kind.rawValue)].names.count, !interns[Int(kind.rawValue)].names[i].isEmpty else { return }
        interns[Int(kind.rawValue)].index.removeValue(forKey: interns[Int(kind.rawValue)].names[i])
        interns[Int(kind.rawValue)].names[i] = ""
        interns[Int(kind.rawValue)].free.append(UInt32(i))
    }
    func lookup(_ kind: CounterKind, _ name: String) -> UInt32? {
        interns[Int(kind.rawValue)].index[name].map { Self.key(kind, $0) }
    }
    func name(of key: UInt32) -> String {
        guard let k = Self.kindOf(key) else { return "?" }
        let n = interns[Int(k.rawValue)].names
        let i = Int(key & 0x0fff_ffff)
        return i < n.count ? n[i] : "?"
    }

    // MARK: Tier placement and roll-up

    /// Which tier and bucket index hold time `t` given the current watermark; nil when older than all retention.
    func place(_ t: Int64) -> (tier: Int, index: Int64)? {
        for (i, spec) in configuration.tiers.enumerated() {
            let idx = floorDiv(t, spec.bucketSeconds)
            if (idx + 1) * spec.bucketSeconds > watermark - spec.retentionSeconds { return (i, idx) }
        }
        return nil
    }

    /// Returns the key the amount was credited to: `key`, or the kind's "(other)" key when the bucket is full and `key` is not in it.
    @discardableResult
    mutating func bump(_ p: (tier: Int, index: Int64), _ key: UInt32, _ c: Counters) -> UInt32 {
        var key = key
        if tiers[p.tier].buckets[p.index]?.count ?? 0 >= configuration.maxKeysPerBucket,
            tiers[p.tier].buckets[p.index]?[key] == nil, let k = Self.kindOf(key)
        {
            key = Self.key(k, 0)
        }
        tiers[p.tier].buckets[p.index, default: [:]][key, default: Counters()].add(c)
        return key
    }

    /// `spilled`: the part of `c` that was credited to the kind's "(other)" key when it was added, whatever `key` holds now. The rest
    /// is taken from `key`, or from "(other)" when `key` is not in the bucket (no record of where it went).
    mutating func unbump(_ p: (tier: Int, index: Int64), _ key: UInt32, _ c: Counters, spilled: Counters = Counters()) {
        guard var bucket = tiers[p.tier].buckets[p.index] else { return }
        func take(_ amount: Counters, from k: UInt32) {
            guard !amount.isZero, var cur = bucket[k] else { return }
            cur.subtract(amount)
            if cur.isZero { bucket.removeValue(forKey: k) } else { bucket[k] = cur }
        }
        if let kind = Self.kindOf(key) {
            let other = Self.key(kind, 0)
            var rest = c
            rest.subtract(spilled)
            take(spilled, from: other)
            take(rest, from: bucket[key] == nil ? other : key)
        } else {
            take(c, from: key)
        }
        if bucket.isEmpty { tiers[p.tier].buckets.removeValue(forKey: p.index) } else { tiers[p.tier].buckets[p.index] = bucket }
    }

    /// Moves the clock forward, rolling aged buckets into coarser tiers and evicting what left the last tier.
    mutating func advance(to now: Int64) {
        guard now > watermark else { return }
        watermark = now
        for i in tiers.indices {
            let spec = configuration.tiers[i]
            let threshold = floorDiv(now - spec.retentionSeconds, spec.bucketSeconds) - 1
            guard threshold > tiers[i].evictedThrough else { continue }
            let from = tiers[i].evictedThrough
            var victims: [Int64] = []
            if from == .min || threshold - from > Int64(tiers[i].buckets.count) {
                victims = tiers[i].buckets.keys.filter { $0 <= threshold }.sorted()
            } else {
                var b = from + 1
                while b <= threshold {
                    if tiers[i].buckets[b] != nil { victims.append(b) }
                    b += 1
                }
            }
            tiers[i].evictedThrough = threshold
            for b in victims {
                guard let data = tiers[i].buckets.removeValue(forKey: b) else { continue }
                guard i + 1 < tiers.count else { continue }
                let nb = b * spec.bucketSeconds / configuration.tiers[i + 1].bucketSeconds
                for (k, c) in data { bump((i + 1, nb), k, c) }
            }
        }
        if now >= nextSweep { sweep() }
    }

    mutating func sweep() {
        nextSweep = watermark + Self.sweepInterval
        let cutoff = watermark - configuration.connectionRetentionSeconds
        var expired: [String] = []
        var fat: [String] = []
        for (id, c) in connections {
            if (c.closedAt >= 0 ? c.closedAt : c.lastSeen) < cutoff {
                expired.append(id)
            } else if c.ledger.count > Self.ledgerCompactionThreshold {
                fat.append(id)
            }
        }
        for id in expired { connections.removeValue(forKey: id) }
        if !hiddenDigests.isEmpty { for (d, t) in hiddenDigests where t < cutoff { hiddenDigests.removeValue(forKey: d) } }
        for id in fat { compactLedger(id) }
    }

    mutating func compactLedger(_ id: String) {
        guard let c = connections[id] else { return }
        var out: [Int64: Counters] = [:]
        var overflowed: [Int64: [UInt32: Counters]] = [:]
        for (t, v) in c.ledger {
            guard let p = place(t) else { continue }
            let slot = p.index * configuration.tiers[p.tier].bucketSeconds
            out[slot, default: Counters()].add(v)
            for (k, part) in c.overflowed[t] ?? [:] { overflowed[slot, default: [:]][k, default: Counters()].add(part) }
        }
        connections[id]!.ledger = out
        connections[id]!.overflowed = overflowed
    }

    // MARK: Ingestion

    func digest(_ id: String) -> Data {
        var h = SHA256()
        h.update(data: salt)
        h.update(data: Data(id.utf8))
        return Data(h.finalize().prefix(16))
    }

    static func derivedDomain(_ host: String, grouping: DomainGrouping = .publicSuffixList) -> String {
        let h = host.lowercased()
        if h.contains(":") || h.allSatisfy({ $0.isNumber || $0 == "." }) { return h }
        switch grouping {
        case .publicSuffixList, .publicSuffixListIncludingPrivate:
            if let list = PublicSuffixList.bundled,
                let d = list.registrableDomain(of: h, sections: grouping == .publicSuffixList ? .icannOnly : .includingPrivate)
            {
                return d
            }
            if PublicSuffixList.bundled != nil { return h.hasSuffix(".") ? String(h.dropLast()) : h }  // a bare suffix or one label
        case .lastTwoLabels: break
        }
        let labels = h.split(separator: ".")
        return labels.count <= 2 ? h : labels.suffix(2).joined(separator: ".")
    }

    /// Applies one operation. Returns nil when accepted.
    @discardableResult
    public mutating func apply(_ op: HistoryOperation) -> RejectReason? {
        switch op {
        case .advance(let t):
            guard t >= 0, t <= Self.maxTime else { return .invalid }
            advance(to: t)
            return nil
        case .ruleMatch(let rule, let at, _):
            guard at >= 0, at <= Self.maxTime, !rule.isEmpty, rule.utf8.count <= ByteReader.maxString else { return .invalid }
            advance(to: at)
            return touchRule(rule, at: at) ? nil : .capacity
        case .event(let e): return applyEvent(e)
        }
    }

    mutating func touchRule(_ rule: String, at: Int64) -> Bool {
        if var u = ruleStats[rule] {
            u.lastMatch = max(u.lastMatch, at)
            u.matchCount &+= 1
            ruleStats[rule] = u
            return true
        }
        guard ruleStats.count < configuration.maxRules else { return false }
        ruleStats[rule] = RuleUsage(lastMatch: at, matchCount: 1)
        return true
    }

    static func fits(_ s: String?) -> Bool { (s?.utf8.count ?? 0) <= ByteReader.maxString }

    mutating func applyEvent(_ e: TrafficEvent) -> RejectReason? {
        guard e.at >= 0, e.at <= Self.maxTime, !e.connectionID.isEmpty, Self.fits(e.connectionID), Self.fits(e.codeIdentity), Self.fits(e.host),
            Self.fits(e.domain), Self.fits(e.remoteAddress), Self.fits(e.ruleID), Self.fits(e.via)
        else { return .invalid }
        advance(to: e.at)
        guard let p = place(e.at) else { return .tooOld }
        let hidden = hiddenDigests.isEmpty ? false : hiddenDigests[digest(e.connectionID)] != nil

        switch e.kind {
        case .open:
            if hidden { return nil }  // identity is never re-created for a hidden connection
            if connections[e.connectionID] != nil { return .duplicateOpen }
            if connections.count >= configuration.maxConnections {
                evictClosedConnections()
                if connections.count >= configuration.maxConnections { return .capacity }
            }
            if let r = e.ruleID, !r.isEmpty, ruleStats[r] == nil, ruleStats.count >= configuration.maxRules { return .capacity }
            let host = e.host.flatMap { $0.isEmpty ? nil : $0 }
            let domain = e.domain.flatMap { $0.isEmpty ? nil : $0.lowercased() } ?? host.map { Self.derivedDomain($0, grouping: configuration.domainGrouping) }
            let ruleID = e.ruleID.flatMap { $0.isEmpty ? nil : $0 }
            let ident = e.codeIdentity.isEmpty ? "(unknown)" : e.codeIdentity
            let via = e.via.flatMap { $0.isEmpty ? nil : $0 }
            let pk = intern(.process, ident)
            let hk = host.map { intern(.host, $0) } ?? Self.none
            let dk = domain.map { intern(.domain, $0) } ?? Self.none
            let rk = ruleID.map { intern(.rule, $0) } ?? Self.none
            var c = Counters(connections: 1)
            if e.outcome == .allowed { c.allowed = 1 } else if e.outcome == .denied { c.denied = 1 }
            connections[e.connectionID] = Conn(
                codeIdentity: ident, host: host, domain: domain, address: e.remoteAddress, port: e.remotePort,
                ruleID: ruleID, outcome: e.outcome, processKey: pk, hostKey: hk, domainKey: dk, ruleKey: rk,
                firstSeen: e.at, lastSeen: e.at, closedAt: -1, totals: c, ledger: [e.at: c], via: via)
            let spilled = credit(c, pk, hk, dk, rk, p)
            for k in spilled { connections[e.connectionID]!.overflowed[e.at, default: [:]][k, default: Counters()].add(c) }
            if let r = ruleID { _ = touchRule(r, at: e.at) }
            return nil

        case .data:
            if hidden {
                let c = Counters(bytesIn: e.bytesIn, bytesOut: e.bytesOut)
                if c.isZero {
                    touchHidden(e)
                    return nil
                }
                totals[Self.allKey, default: Counters()].add(c)
                bump(p, Self.allKey, c)
                totals[Self.hiddenKey, default: Counters()].add(c)
                bump(p, Self.hiddenKey, c)
                touchHidden(e)
                return nil
            }
            guard let ix = connections.index(forKey: e.connectionID) else { return .unknownConnection }
            guard connections.values[ix].closedAt < 0 else { return .closedConnection }
            connections.values[ix].lastSeen = max(connections.values[ix].lastSeen, e.at)
            let c = Counters(bytesIn: e.bytesIn, bytesOut: e.bytesOut)
            if !c.isZero {
                connections.values[ix].totals.add(c)
                connections.values[ix].ledger[e.at, default: Counters()].add(c)
                let v = connections.values[ix]
                let spilled = credit(c, v.processKey, v.hostKey, v.domainKey, v.ruleKey, p)
                for k in spilled { connections.values[ix].overflowed[e.at, default: [:]][k, default: Counters()].add(c) }
            }
            return nil

        case .close:
            if hidden {
                touchHidden(e)
                return nil
            }
            guard let ix = connections.index(forKey: e.connectionID) else { return .unknownConnection }
            if connections.values[ix].closedAt < 0 {
                let t = max(e.at, connections.values[ix].lastSeen)
                connections.values[ix].closedAt = t
                connections.values[ix].lastSeen = t
            }
            return nil
        }
    }

    mutating func touchHidden(_ e: TrafficEvent) {
        let d = digest(e.connectionID)
        hiddenDigests[d] = max(hiddenDigests[d] ?? 0, e.at)
    }

    /// Returns the keys whose share went to the kind's "(other)" key.
    @inline(__always)
    @discardableResult
    mutating func credit(_ c: Counters, _ pk: UInt32, _ hk: UInt32, _ dk: UInt32, _ rk: UInt32, _ p: (tier: Int, index: Int64)) -> Set<UInt32> {
        var spilled: Set<UInt32> = []
        totals[Self.allKey, default: Counters()].add(c)
        bump(p, Self.allKey, c)
        totals[pk, default: Counters()].add(c)
        if bump(p, pk, c) != pk { spilled.insert(pk) }
        if hk != Self.none {
            totals[hk, default: Counters()].add(c)
            if bump(p, hk, c) != hk { spilled.insert(hk) }
        }
        if dk != Self.none {
            totals[dk, default: Counters()].add(c)
            if bump(p, dk, c) != dk { spilled.insert(dk) }
        }
        if rk != Self.none {
            totals[rk, default: Counters()].add(c)
            if bump(p, rk, c) != rk { spilled.insert(rk) }
        }
        return spilled
    }

    mutating func evictClosedConnections() {
        let closed = connections.filter { $0.value.closedAt >= 0 }.sorted { $0.value.closedAt < $1.value.closedAt }
        for (id, _) in closed.prefix(max(1, configuration.maxConnections / 10)) { connections.removeValue(forKey: id) }
    }

    /// Records a rule match that has no traffic event (for example a rule evaluated but the connection never opened).
    public mutating func recordRuleMatch(ruleID: String, at: Int64) -> RejectReason? { apply(.ruleMatch(ruleID: ruleID, at: at)) }

    /// Forgets usage statistics of a deleted rule. Time series and totals keyed by the rule stay as history.
    public mutating func forgetRule(_ ruleID: String) { ruleStats.removeValue(forKey: ruleID) }

    // MARK: Hiding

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

    /// True when nothing at all has been recorded (used to avoid keeping partitions created by rejected events).
    var isEmpty: Bool { connections.isEmpty && totals.isEmpty && ruleStats.isEmpty && hiddenDigests.isEmpty }
}
