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
/// tier (roll-up), and dropped when it ages out of the last tier, unless that tier keeps its buckets forever.
/// Totals therefore never double count. The key tables and the tiers are `KeyTable` and `TierBuckets`; this type
/// keeps the rows, their ledgers, ingestion and hiding together, because `hide` must undo exactly what ingestion added.
struct UserTrafficHistory: Sendable {
    static let none = UInt32.max
    /// Year 3000; larger timestamps are rejected so bucket arithmetic cannot overflow.
    static let maxTime: Int64 = 32_503_680_000
    static let ledgerCompactionThreshold = 512
    static let sweepInterval: Int64 = 600

    struct Conn: Sendable {
        /// Who connected where. Shared with every row that agrees on it (`SharedValues`); the accessors are beside `RowFacts`.
        var facts: RowFacts
        var firstSeen: Int64, lastSeen: Int64, closedAt: Int64
        var totals: Counters
        /// Contribution per time slot, kept so `hide` can subtract exactly what this connection added.
        var ledger: CounterMap<Int64>
        /// Per ledger slot and key, the part of the contribution that went to the kind's "(other)" key because the bucket was full
        /// (BUG-MON-05). Persisted from snapshot version 4 on, so a `hide` after a restart subtracts it from the right key.
        var overflowed: [Int64: [UInt32: Counters]] = [:]
        /// When the flow of `detail` started; 0 for a row without one.
        var startedAt: Int64 = 0
        /// The filter's latest accepted report.
        var report: ReportState? = nil
    }

    public let configuration: HistoryConfiguration
    /// How full a bucket of each tier may get (`TierSpec.bucketKeyCap`, else `maxKeysPerBucket`).
    let keyCaps: [TierBuckets.KeyCap]
    var salt: [UInt8]
    var watermark: Int64 = 0
    var nextSweep: Int64 = 0
    var interns: [KeyTable]
    var tiers: [TierBuckets]
    var totals: [UInt32: Counters] = [:]
    var connections: [String: Conn] = [:]
    var hiddenDigests: [Data: Int64] = [:]
    var ruleStats: [String: RuleUsage] = [:]
    var destinations = DestinationTable()
    /// Keeps equal texts and row facts in memory once. No part of the history itself: the snapshot holds none of it.
    var shared = SharedValues()
    /// Names the name sweep folded into "(other)" since the store began.
    var foldedNames: UInt64 = 0
    /// Until when a kind's name sweep is not tried again, because the last one could free nothing.
    var nameSweepPause: [CounterKind: Int64] = [:]

    public init(configuration: HistoryConfiguration = HistoryConfiguration(), salt: [UInt8]? = nil) throws {
        try configuration.validate()
        self.configuration = configuration
        keyCaps = configuration.tiers.map { spec in spec.bucketKeyCap.map { .perKind($0) } ?? .perBucket(configuration.maxKeysPerBucket) }
        self.salt = salt ?? (0..<16).map { _ in UInt8.random(in: 0...255) }
        tiers = Array(repeating: TierBuckets(), count: configuration.tiers.count)
        interns = Self.emptyKeyTables()
    }

    /// One key table per kind, holding only the kind's fixed name.
    static func emptyKeyTables() -> [KeyTable] {
        CounterKind.allCases.map { k in
            switch k {
            case .all: return KeyTable(fixedName: "All traffic")
            case .hidden: return KeyTable(fixedName: "Hidden Connections")
            case .process, .host, .domain, .rule: return KeyTable(fixedName: "(other)")
            }
        }
    }

    // MARK: Keys

    /// A counter key is the kind in the top 4 bits and the slot in its kind's table below them; slot 0 is the fixed name.
    static let slotMask: UInt32 = 0x0fff_ffff
    @inline(__always) static func key(_ kind: CounterKind, _ idx: UInt32) -> UInt32 { kind.rawValue << 28 | idx }
    @inline(__always) static func kindOf(_ key: UInt32) -> CounterKind? { CounterKind(rawValue: key >> 28) }
    /// The kind's "(other)" key (or its one key, for the single-key kinds).
    @inline(__always) static func otherKey(of key: UInt32) -> UInt32 { key & ~slotMask }
    @inline(__always) static func isNamed(_ key: UInt32) -> Bool { key & slotMask != 0 }
    static let allKey = key(.all, 0)
    static let hiddenKey = key(.hidden, 0)

    /// The key of `name`. A full table makes room with the name sweep when a tier folds swept names; otherwise, or when nothing
    /// can be swept, the name counts as "(other)".
    mutating func intern(_ kind: CounterKind, _ name: String) -> UInt32 {
        let k = Int(kind.rawValue)
        if let slot = interns[k].intern(name, limit: configuration.maxKeysPerKind) { return Self.key(kind, slot) }
        if sweepsNames, makesRoom(for: kind), let slot = interns[k].intern(name, limit: configuration.maxKeysPerKind) { return Self.key(kind, slot) }
        return Self.key(kind, 0)
    }
    /// Forgets a name nothing refers to any more, so hidden identities do not linger in the key tables.
    mutating func releaseIfUnused(_ key: UInt32) {
        guard totals[key] == nil, let kind = Self.kindOf(key), !kind.isSingleKey else { return }
        interns[Int(kind.rawValue)].release(key & Self.slotMask)
    }
    func lookup(_ kind: CounterKind, _ name: String) -> UInt32? { interns[Int(kind.rawValue)].slot(of: name).map { Self.key(kind, $0) } }
    func name(of key: UInt32) -> String {
        guard let k = Self.kindOf(key) else { return "?" }
        return interns[Int(k.rawValue)].name(at: key & Self.slotMask)
    }

    // MARK: Tier placement and roll-up

    /// The latest bucket of a tier that has aged out of it at `now`.
    func agedIndex(of spec: TierSpec, at now: Int64) -> Int64 { floorDiv(now - spec.retentionSeconds, spec.bucketSeconds) - 1 }

    /// Which tier and bucket index hold time `t` given the current watermark; nil when older than all retention.
    func place(_ t: Int64) -> (tier: Int, index: Int64)? {
        for (i, spec) in configuration.tiers.enumerated() {
            let idx = floorDiv(t, spec.bucketSeconds)
            if spec.keepsForever || (idx + 1) * spec.bucketSeconds > watermark - spec.retentionSeconds { return (i, idx) }
        }
        return nil
    }

    /// Returns the key the amount was credited to: `key`, or the kind's "(other)" key when the bucket is full and `key` is not in it.
    @discardableResult
    mutating func bump(_ p: (tier: Int, index: Int64), _ key: UInt32, _ c: Counters) -> UInt32 {
        tiers[p.tier].add(c, to: key, at: p.index, cap: keyCaps[p.tier])
    }

    /// See `TierBuckets.subtract`.
    mutating func unbump(_ p: (tier: Int, index: Int64), _ key: UInt32, _ c: Counters, spilled: Counters = Counters()) {
        tiers[p.tier].subtract(c, from: key, at: p.index, spilled: spilled)
    }

    /// Moves the clock forward, rolling aged buckets into coarser tiers and evicting what left the last tier.
    mutating func advance(to now: Int64) {
        guard now > watermark else { return }
        let slept = watermark > 0 && now - watermark > configuration.longestSilence
        watermark = now
        for i in tiers.indices where !configuration.tiers[i].keepsForever {
            let spec = configuration.tiers[i]
            for (b, entries) in tiers[i].takeAged(through: agedIndex(of: spec, at: now)) where i + 1 < tiers.count {
                tiers[i + 1].rollIn(entries, at: b * spec.bucketSeconds / configuration.tiers[i + 1].bucketSeconds, cap: keyCaps[i + 1])
            }
        }
        if slept {
            sweep(closedOnly: true)
            nextSweep = now + configuration.longestSilence
        } else if now >= nextSweep {
            sweep()
        }
    }

    /// `closedOnly` is for the moment after a sleep: the connections that go on, the hidden ones too, had no chance to report yet.
    private mutating func sweep(closedOnly: Bool = false) {
        nextSweep = watermark + Self.sweepInterval
        let cutoff = watermark - configuration.connectionRetentionSeconds
        let openCutoff = watermark - (configuration.openRetentionSeconds ?? configuration.connectionRetentionSeconds)
        var expired: [String] = []
        var fat: [String] = []
        // Each field is read in place: a copy of every row, made only to look at it, is most of the time of a sweep.
        for index in connections.indices {
            let closedAt = connections.values[index].closedAt
            if closedAt >= 0 ? closedAt < cutoff : !closedOnly && connections.values[index].lastSeen < openCutoff {
                expired.append(connections.keys[index])
            } else if connections.values[index].ledger.count > Self.ledgerCompactionThreshold {
                fat.append(connections.keys[index])
            }
        }
        for id in expired { connections.removeValue(forKey: id) }
        noteRowsGone(expired.count)
        if !closedOnly, !hiddenDigests.isEmpty { for (d, t) in hiddenDigests where t < openCutoff { hiddenDigests.removeValue(forKey: d) } }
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
        connections[id]!.ledger = CounterMap(out)
        connections[id]!.overflowed = overflowed
    }

    // MARK: Ingestion

    func digest(_ id: String) -> Data {
        var h = SHA256()
        h.update(data: salt)
        h.update(data: Data(id.utf8))
        return Data(h.finalize().prefix(16))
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
        case .report(let id, let state, _): return recordReport(id, state)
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

    /// Whether the decoder reads every text and the detail of `e` back.
    static func fits(_ e: TrafficEvent) -> Bool {
        fits(e.connectionID) && fits(e.codeIdentity) && fits(e.host) && fits(e.domain) && fits(e.remoteAddress) && fits(e.ruleID) && fits(e.via)
            && (e.detail?.isValid ?? !e.wasCounted)
    }

    static func isValid(_ e: TrafficEvent) -> Bool { e.at >= 0 && e.at <= maxTime && !e.connectionID.isEmpty && fits(e) }

    mutating func applyEvent(_ e: TrafficEvent) -> RejectReason? {
        if e.connectionID.isEmpty { return applyNameless(e) }
        guard Self.isValid(e) else { return .invalid }
        advance(to: e.at)
        guard let p = place(e.at) else { return .tooOld }
        let hidden = hiddenDigests.isEmpty ? false : hiddenDigests[digest(e.connectionID)] != nil
        switch e.kind {
        case .open: return hidden ? nil : openConnection(e, at: p)  // identity is never re-created for a hidden connection
        case .data: return hidden ? recordHiddenData(e, at: p) : recordData(e, at: p)
        case .close:
            if hidden {
                touchHidden(e)
                return nil
            }
            return closeConnection(e)
        }
    }

    private mutating func openConnection(_ e: TrafficEvent, at p: (tier: Int, index: Int64)) -> RejectReason? {
        // A connection that outlives the service is closed when the service stops and opened again by the next one: one row, counted once. macOS
        // now and then gives a new connection an identifier it used before; that one is told apart by its program and server.
        if let ix = connections.index(forKey: e.connectionID) {
            let known = connections.values[ix]
            guard known.closedAt >= 0, known.codeIdentity == e.codeIdentity, known.address == e.remoteAddress, known.port == e.remotePort else {
                return .duplicateOpen
            }
            connections.values[ix].closedAt = -1
            noteSeen(ix, at: e.at)
            return nil
        }
        if connections.count >= configuration.maxConnections {
            evictClosedConnections()
            if connections.count >= configuration.maxConnections { return .capacity }
        }
        if let r = e.ruleID, !r.isEmpty, ruleStats[r] == nil, ruleStats.count >= configuration.maxRules { return .capacity }
        // Shared before the key tables take them, so a name is the same text there and in every row.
        let host = shared.string(e.host.flatMap { $0.isEmpty ? nil : $0 })
        // Some letters take more bytes in lower case, so a name that just fits can give a domain the snapshot could not be read with.
        let domain = (e.domain.flatMap { $0.isEmpty ? nil : $0.lowercased() } ?? host.map { configuration.domainGrouping.domain(of: $0) })
            .flatMap { Self.fits($0) ? $0 : nil }
        let sharedDomain = shared.string(domain)
        let ruleID = shared.string(e.ruleID.flatMap { $0.isEmpty ? nil : $0 })
        let ident = shared.string(e.codeIdentity.isEmpty ? "(unknown)" : e.codeIdentity)
        let address = shared.string(e.remoteAddress)
        let pk = intern(.process, ident)
        let hk = host.map { intern(.host, $0) } ?? Self.none
        let dk = sharedDomain.map { intern(.domain, $0) } ?? Self.none
        let rk = ruleID.map { intern(.rule, $0) } ?? Self.none
        var c = Counters(connections: e.wasCounted ? 0 : 1)
        if e.outcome == .allowed { c.allowed = c.connections } else if e.outcome == .denied { c.denied = c.connections }
        var row = Conn(
            codeIdentity: ident, host: host, domain: sharedDomain, address: address, port: e.remotePort,
            ruleID: ruleID, outcome: e.outcome, processKey: pk, hostKey: hk, domainKey: dk, ruleKey: rk,
            firstSeen: e.at, lastSeen: e.at, closedAt: -1, totals: c, ledger: CounterMap(e.at, c),
            via: shared.string(e.via.flatMap { $0.isEmpty ? nil : $0 }), detail: e.detail.map { shared.detail($0) })
        row.facts = shared.row(row.facts)
        connections[e.connectionID] = row
        let spilled = credit(c, pk, hk, dk, rk, p)
        for k in spilled { connections[e.connectionID]!.overflowed[e.at, default: [:]][k, default: Counters()].add(c) }
        if configuration.maxDestinations > 0, hk != Self.none {
            destinations.recordOpen(
                DestinationTable.Key(process: pk, host: hk), at: e.at, counters: c, ruleKey: rk, address: address,
                limit: configuration.maxDestinations)
        }
        if let r = ruleID, !e.wasCounted { _ = touchRule(r, at: e.at) }
        return nil
    }

    /// Bytes of a hidden connection go to `all` and `hidden` only.
    private mutating func recordHiddenData(_ e: TrafficEvent, at p: (tier: Int, index: Int64)) -> RejectReason? {
        let c = Counters(bytesIn: e.bytesIn, bytesOut: e.bytesOut)
        if !c.isZero {
            totals[Self.allKey, default: Counters()].add(c)
            bump(p, Self.allKey, c)
            totals[Self.hiddenKey, default: Counters()].add(c)
            bump(p, Self.hiddenKey, c)
        }
        touchHidden(e)
        return nil
    }

    private mutating func recordData(_ e: TrafficEvent, at p: (tier: Int, index: Int64)) -> RejectReason? {
        guard let ix = connections.index(forKey: e.connectionID) else { return .unknownConnection }
        guard connections.values[ix].closedAt < 0 else { return .closedConnection }
        noteSeen(ix, at: e.at)
        let c = Counters(bytesIn: e.bytesIn, bytesOut: e.bytesOut)
        guard !c.isZero else { return nil }
        connections.values[ix].totals.add(c)
        connections.values[ix].ledger[e.at, default: Counters()].add(c)
        let v = connections.values[ix]
        let spilled = credit(c, v.processKey, v.hostKey, v.domainKey, v.ruleKey, p)
        for k in spilled { connections.values[ix].overflowed[e.at, default: [:]][k, default: Counters()].add(c) }
        if configuration.maxDestinations > 0, v.hostKey != Self.none {
            destinations.recordData(DestinationTable.Key(process: v.processKey, host: v.hostKey), counters: c)
        }
        return nil
    }

    /// A row and its destination were seen last at the same moment, also when the connection opens again, stays quiet or ends.
    private mutating func noteSeen(_ ix: [String: Conn].Index, at: Int64) {
        connections.values[ix].lastSeen = max(connections.values[ix].lastSeen, at)
        let row = connections.values[ix].facts
        guard configuration.maxDestinations > 0, row.hostKey != Self.none else { return }
        destinations.noteSeen(DestinationTable.Key(process: row.processKey, host: row.hostKey), at: at)
    }

    private mutating func closeConnection(_ e: TrafficEvent) -> RejectReason? {
        guard let ix = connections.index(forKey: e.connectionID) else { return .unknownConnection }
        if connections.values[ix].closedAt < 0 {
            let t = max(e.at, connections.values[ix].lastSeen)
            connections.values[ix].closedAt = t
            noteSeen(ix, at: t)
        }
        return nil
    }

    /// Keeps the filter's latest accepted report on the row. A hidden connection keeps none.
    private mutating func recordReport(_ id: String, _ state: ReportState) -> RejectReason? {
        guard !id.isEmpty, Self.fits(id), state.reportedAt >= 0, state.reportedAt <= Self.maxTime else { return .invalid }
        if !hiddenDigests.isEmpty, hiddenDigests[digest(id)] != nil { return nil }
        guard connections[id] != nil else { return .unknownConnection }
        connections[id]!.report = state
        return nil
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
        for k in [pk, hk, dk, rk] where k != Self.none {
            totals[k, default: Counters()].add(c)
            if bump(p, k, c) != k { spilled.insert(k) }
        }
        return spilled
    }

    /// The rows closed longest ago go, then the lowest identifier, so a journal replay drops the same rows.
    mutating func evictClosedConnections() {
        let closed = connections.filter { $0.value.closedAt >= 0 }.sorted { ($0.value.closedAt, $0.key) < ($1.value.closedAt, $1.key) }
        let gone = closed.prefix(max(1, configuration.maxConnections / 10))
        for (id, _) in gone { connections.removeValue(forKey: id) }
        noteRowsGone(gone.count)
    }

    /// Records a rule match that has no traffic event (for example a rule evaluated but the connection never opened).
    public mutating func recordRuleMatch(ruleID: String, at: Int64) -> RejectReason? { apply(.ruleMatch(ruleID: ruleID, at: at)) }

    /// Forgets usage statistics of a deleted rule. Time series and totals keyed by the rule stay as history.
    public mutating func forgetRule(_ ruleID: String) -> Bool { ruleStats.removeValue(forKey: ruleID) != nil }

    /// True when nothing at all has been recorded (used to avoid keeping partitions created by rejected events).
    var isEmpty: Bool { connections.isEmpty && totals.isEmpty && ruleStats.isEmpty && hiddenDigests.isEmpty }
}
