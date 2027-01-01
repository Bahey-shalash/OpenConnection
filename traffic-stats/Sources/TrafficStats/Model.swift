import Foundation

/// Additive counters kept per key and per time bucket. Arithmetic saturates instead of trapping.
public struct Counters: Sendable, Equatable {
    public var bytesIn: UInt64 = 0
    public var bytesOut: UInt64 = 0
    public var connections: UInt64 = 0
    public var allowed: UInt64 = 0
    public var denied: UInt64 = 0
    public init(bytesIn: UInt64 = 0, bytesOut: UInt64 = 0, connections: UInt64 = 0, allowed: UInt64 = 0, denied: UInt64 = 0) {
        self.bytesIn = bytesIn
        self.bytesOut = bytesOut
        self.connections = connections
        self.allowed = allowed
        self.denied = denied
    }
    public var totalBytes: UInt64 {
        let (v, o) = bytesIn.addingReportingOverflow(bytesOut)
        return o ? .max : v
    }
    public var isZero: Bool { bytesIn == 0 && bytesOut == 0 && connections == 0 && allowed == 0 && denied == 0 }
    @inline(__always) static func sat(_ a: inout UInt64, _ b: UInt64) {
        let (v, o) = a.addingReportingOverflow(b)
        a = o ? .max : v
    }
    @inline(__always) public mutating func add(_ o: Counters) {
        Self.sat(&bytesIn, o.bytesIn)
        Self.sat(&bytesOut, o.bytesOut)
        Self.sat(&connections, o.connections)
        Self.sat(&allowed, o.allowed)
        Self.sat(&denied, o.denied)
    }
    @inline(__always) public mutating func subtract(_ o: Counters) {
        bytesIn = bytesIn > o.bytesIn ? bytesIn - o.bytesIn : 0
        bytesOut = bytesOut > o.bytesOut ? bytesOut - o.bytesOut : 0
        connections = connections > o.connections ? connections - o.connections : 0
        allowed = allowed > o.allowed ? allowed - o.allowed : 0
        denied = denied > o.denied ? denied - o.denied : 0
    }
}

/// The dimension a counter is attributed to. `all` and `hidden` are single-key kinds.
public enum CounterKind: UInt32, Sendable, CaseIterable {
    case all = 0, process, host, domain, rule, hidden

    /// `all` and `hidden` have one key each, so no cap ever applies to them.
    public var isSingleKey: Bool { self == .all || self == .hidden }
}

public enum Outcome: UInt8, Sendable, Equatable { case unknown = 0, allowed = 1, denied = 2 }

/// One observation from a trusted adapter. `open` carries identity, `data` carries byte deltas
/// (not cumulative), `close` ends the connection. `at` is Unix seconds.
public struct TrafficEvent: Sendable, Equatable {
    public enum Kind: UInt8, Sendable { case open = 1, data = 2, close = 3 }
    public var kind: Kind
    public var at: Int64
    public var connectionID: String
    public var codeIdentity: String
    public var host: String?
    public var domain: String?
    public var remoteAddress: String?
    public var remotePort: UInt16
    public var ruleID: String?
    public var outcome: Outcome
    public var bytesIn: UInt64
    public var bytesOut: UInt64
    /// The macOS user (UID) the connection belongs to. The trusted adapter must take it from the kernel/audit token,
    /// never from a client claim. Events that omit it belong to user 0, which keeps single-user callers working.
    public var userID: UInt32 = 0
    /// Open events only: executable path of the helper process that actually opened the socket when it differs from
    /// `codeIdentity` (the responsible app), for "App via helper" rows. Metadata only; counters stay keyed by `codeIdentity`.
    public var via: String? = nil
    /// Open events only: the row's detail fields for the `history` reply. Metadata only, like `via`.
    public var detail: ConnectionDetail? = nil
    /// Open events with detail only: the connection was counted before, without a row or in one that is gone. It gets a row and adds nothing to
    /// the counters or to its rule.
    public var wasCounted = false

    public static func open(
        at: Int64, connectionID: String, codeIdentity: String, host: String? = nil, domain: String? = nil,
        remoteAddress: String? = nil, remotePort: UInt16 = 0, ruleID: String? = nil, outcome: Outcome,
        userID: UInt32 = 0, via: String? = nil, detail: ConnectionDetail? = nil
    ) -> TrafficEvent {
        TrafficEvent(
            kind: .open, at: at, connectionID: connectionID, codeIdentity: codeIdentity, host: host, domain: domain,
            remoteAddress: remoteAddress, remotePort: remotePort, ruleID: ruleID, outcome: outcome, bytesIn: 0, bytesOut: 0, userID: userID, via: via,
            detail: detail)
    }
    public static func data(at: Int64, connectionID: String, bytesIn: UInt64, bytesOut: UInt64, userID: UInt32 = 0) -> TrafficEvent {
        TrafficEvent(
            kind: .data, at: at, connectionID: connectionID, codeIdentity: "", host: nil, domain: nil,
            remoteAddress: nil, remotePort: 0, ruleID: nil, outcome: .unknown, bytesIn: bytesIn, bytesOut: bytesOut, userID: userID)
    }
    public static func close(at: Int64, connectionID: String, userID: UInt32 = 0) -> TrafficEvent {
        TrafficEvent(
            kind: .close, at: at, connectionID: connectionID, codeIdentity: "", host: nil, domain: nil,
            remoteAddress: nil, remotePort: 0, ruleID: nil, outcome: .unknown, bytesIn: 0, bytesOut: 0, userID: userID)
    }
    /// Traffic that is counted but not kept, while the recording switch is off: no ID and no names, so it adds to the `all` key only
    /// and makes no row, name or destination. An open event counts one connection and its outcome, a data event its bytes.
    public static func nameless(
        _ kind: Kind, at: Int64, outcome: Outcome = .unknown, bytesIn: UInt64 = 0, bytesOut: UInt64 = 0, userID: UInt32 = 0
    ) -> TrafficEvent {
        TrafficEvent(
            kind: kind, at: at, connectionID: "", codeIdentity: "", host: nil, domain: nil, remoteAddress: nil, remotePort: 0, ruleID: nil,
            outcome: kind == .open ? outcome : .unknown, bytesIn: kind == .data ? bytesIn : 0, bytesOut: kind == .data ? bytesOut : 0, userID: userID)
    }
}

/// A journaled mutation. Replaying the same operations on the same snapshot yields the same state.
public enum HistoryOperation: Sendable, Equatable {
    case event(TrafficEvent)
    case ruleMatch(ruleID: String, at: Int64, userID: UInt32 = 0)
    /// The filter's latest accepted report of a stored connection. It does not move the clock.
    case report(connectionID: String, state: ReportState, userID: UInt32 = 0)
    /// Moves the clock of every user's data.
    case advance(to: Int64)

    /// The time the operation is stamped with, which must not lie in the future.
    var time: Int64 {
        switch self {
        case .event(let e): e.at
        case .ruleMatch(_, let at, _): at
        case .report(_, let state, _): state.reportedAt
        case .advance(let t): t
        }
    }
}

public enum RejectReason: String, Sendable, CaseIterable {
    case invalid, timeOutOfRange, tooOld, unknownConnection, closedConnection, capacity, duplicateOpen
}

public struct IngestReport: Sendable, Equatable {
    public var accepted = 0
    public var rejected: [RejectReason: Int] = [:]
    public init() {}
}

/// One resolution of the time buckets: the bucket size, how long a bucket stays before it rolls into the next tier, and how many
/// keys a bucket may name.
public struct TierSpec: Sendable, Equatable {
    public var bucketSeconds: Int64
    /// 0 on a tier that keeps its buckets forever.
    public var retentionSeconds: Int64
    /// Keeps its buckets forever. Only the last tier may.
    public var keepsForever = false
    /// Named keys of each kind in one bucket; the rest goes to the kind's "(other)" key. nil applies `maxKeysPerBucket` to all kinds
    /// together, the rule of the first four tiers.
    public var bucketKeyCap: Int?
    /// The name sweep folds the names it frees into "(other)" in this tier (the long tiers). The other tiers keep every name they hold.
    public var foldsSweptNames = false

    public init(bucketSeconds: Int64, retentionSeconds: Int64, bucketKeyCap: Int? = nil, foldsSweptNames: Bool = false) {
        self.bucketSeconds = bucketSeconds
        self.retentionSeconds = retentionSeconds
        self.bucketKeyCap = bucketKeyCap
        self.foldsSweptNames = foldsSweptNames
    }

    /// A last tier that never drops a bucket.
    public static func forever(bucketSeconds: Int64, bucketKeyCap: Int? = nil, foldsSweptNames: Bool = true) -> TierSpec {
        var spec = TierSpec(bucketSeconds: bucketSeconds, retentionSeconds: 0, bucketKeyCap: bucketKeyCap, foldsSweptNames: foldsSweptNames)
        spec.keepsForever = true
        return spec
    }

    /// True when the snapshot versions before 4 can hold this tier: no forever flag, no per-kind cap, no sweep folding.
    var hasPlainShape: Bool { !keepsForever && bucketKeyCap == nil && !foldsSweptNames }
}

public enum DomainGrouping: Sendable, Equatable {
    /// Registrable domain from the bundled Public Suffix List, ICANN section only: `www.bbc.co.uk` -> `bbc.co.uk`,
    /// `a.github.io` -> `github.io`. Hosts that have no registrable domain (IP literals, bare suffixes) stay whole.
    case publicSuffixList
    /// Same, but private-section suffixes such as `github.io` and `cloudfront.net` also count: `a.github.io` stays `a.github.io`.
    case publicSuffixListIncludingPrivate
    /// The old behavior: the last two labels. Wrong for `co.uk`-style suffixes; kept for comparison and tests.
    case lastTwoLabels
}

public struct HistoryConfiguration: Sendable, Equatable {
    /// The four tiers every store had before the tiers past 3 days: 1 s for 5 minutes, 10 s for an hour, 1 minute for a day and
    /// 10 minutes for 3 days. Snapshots of versions 1 and 3 with these load into a configuration that adds tiers after them.
    public static let threeDayTiers = [
        TierSpec(bucketSeconds: 1, retentionSeconds: 300),
        TierSpec(bucketSeconds: 10, retentionSeconds: 3600),
        TierSpec(bucketSeconds: 60, retentionSeconds: 86_400),
        TierSpec(bucketSeconds: 600, retentionSeconds: 259_200)
    ]

    /// The one history store's configuration (history-store-design.md, section 2): the four tiers of 3 days, then 1 hour for 35
    /// days, 1 day for 400 days and 30 days forever with 500, 2,000 and 5,000 named keys per kind and bucket, the name sweep
    /// folding into the last two, and a destination table of 200,000 pairs per user.
    public static var allTime: HistoryConfiguration {
        var configuration = HistoryConfiguration()
        configuration.tiers += [
            TierSpec(bucketSeconds: 3_600, retentionSeconds: 35 * 86_400, bucketKeyCap: 500),
            TierSpec(bucketSeconds: 86_400, retentionSeconds: 400 * 86_400, bucketKeyCap: 2_000, foldsSweptNames: true),
            .forever(bucketSeconds: 30 * 86_400, bucketKeyCap: 5_000)
        ]
        configuration.maxDestinations = 200_000
        return configuration
    }

    /// Finest first. Defaults mirror the vendor file names traffic-5-5m-1s, 4-1h-10s, 3-1d-1m, 2-3d-10m.
    public var tiers: [TierSpec] = threeDayTiers
    public var maxKeysPerKind = 100_000
    public var maxKeysPerBucket = 50_000
    public var maxConnections = 50_000
    public var maxHiddenDigests = 200_000
    public var maxRules = 100_000
    /// (process, host) pairs kept per user for good. 0 keeps no destination table.
    public var maxDestinations = 0
    /// Closed (or stale) connection detail and hidden digests older than this are dropped.
    public var connectionRetentionSeconds: Int64 = 259_200
    /// The same for connections not known to be closed and for hidden digests, when it differs: a quiet connection may go on.
    public var openRetentionSeconds: Int64?
    /// A writer that reports even silent connections says here how often at the latest. A longer time without any operation then means that
    /// the Mac slept, and connections not known to be closed get that time to report before they count as stale. The default knows no sleep.
    public var longestSilence: Int64 = .max
    /// `PersistentTrafficHistory` refuses events more than this many seconds ahead of its wall clock, so one bogus
    /// timestamp cannot roll the clock forward and evict history. The pure core does not look at wall time.
    public var maxFutureSkew: Int64 = 300
    /// Each user has an independent partition bounded by the limits above; this bounds the number of partitions.
    public var maxUsers = 1024
    /// How the `domain` of a connection is derived from its host when the adapter gives none.
    public var domainGrouping: DomainGrouping = .publicSuffixList
    public init() {}

    func validate() throws {
        guard !tiers.isEmpty, tiers.count <= 8 else { throw TrafficStatsError.invalidConfiguration("1...8 tiers required") }
        for (i, t) in tiers.enumerated() {
            guard t.bucketSeconds > 0, t.bucketKeyCap.map({ $0 >= 1 }) ?? true else { throw TrafficStatsError.invalidConfiguration("tier \(i) shape") }
            if t.keepsForever {
                guard i == tiers.count - 1, t.retentionSeconds == 0 else { throw TrafficStatsError.invalidConfiguration("only the last tier keeps forever") }
            } else {
                guard t.retentionSeconds >= t.bucketSeconds, t.retentionSeconds % t.bucketSeconds == 0, t.retentionSeconds / t.bucketSeconds <= 100_000
                else { throw TrafficStatsError.invalidConfiguration("tier \(i) shape") }
            }
            if i > 0 {
                let p = tiers[i - 1]
                guard t.bucketSeconds > p.bucketSeconds, t.bucketSeconds % p.bucketSeconds == 0, t.keepsForever || t.retentionSeconds > p.retentionSeconds
                else { throw TrafficStatsError.invalidConfiguration("tier \(i) must be a coarser multiple with longer retention") }
            }
        }
        guard maxKeysPerKind >= 2, maxKeysPerKind < 1 << 28, maxKeysPerBucket >= 4, maxConnections > 0, maxHiddenDigests > 0,
            maxRules > 0, maxDestinations >= 0, connectionRetentionSeconds > 0, openRetentionSeconds ?? 1 > 0, longestSilence > 0,
            maxFutureSkew >= 0, maxUsers > 0, maxUsers <= 1 << 20
        else { throw TrafficStatsError.invalidConfiguration("limits") }
    }
}

/// Which users a query covers. Non-administrative callers must always pass `.user(theirOwnUID)`: `.users` and `.all` are administrator
/// views, and `.all` is the default only so that single-user callers keep working.
public enum UserScope: Sendable, Equatable, Hashable {
    case all
    case user(UInt32)
    case users(Set<UInt32>)

    func contains(_ user: UInt32) -> Bool {
        switch self {
        case .all: true
        case .user(let only): user == only
        case .users(let users): users.contains(user)
        }
    }
}

// MARK: Query types

public enum RankMetric: Sendable { case totalBytes, bytesIn, bytesOut, connections }

public struct RankedEntry: Sendable, Equatable {
    public var name: String
    public var counters: Counters
    public init(name: String, counters: Counters) {
        self.name = name
        self.counters = counters
    }
}

public struct SeriesPoint: Sendable, Equatable {
    public var start: Int64
    public var counters: Counters
    public init(start: Int64, counters: Counters) {
        self.start = start
        self.counters = counters
    }
}

public struct RuleUsage: Sendable, Equatable {
    public var lastMatch: Int64
    public var matchCount: UInt64
}

public struct ConnectionSummary: Sendable, Equatable {
    public var connectionID: String
    public var codeIdentity: String
    public var host: String?
    public var domain: String?
    public var remoteAddress: String?
    public var remotePort: UInt16
    public var ruleID: String?
    public var outcome: Outcome
    public var firstSeen: Int64
    public var lastSeen: Int64
    public var closedAt: Int64?
    public var bytesIn: UInt64
    public var bytesOut: UInt64
    /// Owner of the connection. 0 for events recorded without a user.
    public var userID: UInt32 = 0
    /// Helper executable path when a different process than `codeIdentity` opened the socket; nil otherwise.
    public var via: String? = nil
    /// The row's detail fields, when its open event carried them.
    public var detail: ConnectionDetail? = nil
    /// The filter's latest accepted report, when one was recorded.
    public var report: ReportState? = nil
}

public struct ConnectionFilter: Sendable {
    public var codeIdentity: String?
    public var hostContains: String?
    /// Part of anything a row is known by: its program, the helper it went through, its site and its address.
    public var text: String?
    public var domain: String?
    public var ruleID: String?
    public var outcome: Outcome?
    /// A row of an old version has no direction and matches neither.
    public var direction: FlowDirection?
    public var activeOnly: Bool?
    public var seenSince: Int64?
    public var seenUntil: Int64?
    public var minTotalBytes: UInt64?
    public init() {}
}

public enum ConnectionSort: Sendable { case lastSeenDescending, totalBytesDescending, firstSeenAscending }
