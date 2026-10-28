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

    public static func open(
        at: Int64, connectionID: String, codeIdentity: String, host: String? = nil, domain: String? = nil,
        remoteAddress: String? = nil, remotePort: UInt16 = 0, ruleID: String? = nil, outcome: Outcome,
        userID: UInt32 = 0, via: String? = nil
    ) -> TrafficEvent {
        TrafficEvent(
            kind: .open, at: at, connectionID: connectionID, codeIdentity: codeIdentity, host: host, domain: domain,
            remoteAddress: remoteAddress, remotePort: remotePort, ruleID: ruleID, outcome: outcome, bytesIn: 0, bytesOut: 0, userID: userID, via: via)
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
}

/// A journaled mutation. Replaying the same operations on the same snapshot yields the same state.
public enum HistoryOperation: Sendable, Equatable {
    case event(TrafficEvent)
    case ruleMatch(ruleID: String, at: Int64, userID: UInt32 = 0)
    /// Moves the clock of every user's data.
    case advance(to: Int64)
}

public enum RejectReason: String, Sendable, CaseIterable {
    case invalid, timeOutOfRange, tooOld, unknownConnection, closedConnection, capacity, duplicateOpen
}

public struct IngestReport: Sendable, Equatable {
    public var accepted = 0
    public var rejected: [RejectReason: Int] = [:]
    public var rejectedTotal: Int { rejected.values.reduce(0, +) }
    public init() {}
}

public struct TierSpec: Sendable, Equatable {
    public var bucketSeconds: Int64
    public var retentionSeconds: Int64
    public init(bucketSeconds: Int64, retentionSeconds: Int64) {
        self.bucketSeconds = bucketSeconds
        self.retentionSeconds = retentionSeconds
    }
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
    /// Finest first. Defaults mirror the vendor file names traffic-5-5m-1s, 4-1h-10s, 3-1d-1m, 2-3d-10m.
    public var tiers: [TierSpec] = [
        TierSpec(bucketSeconds: 1, retentionSeconds: 300),
        TierSpec(bucketSeconds: 10, retentionSeconds: 3600),
        TierSpec(bucketSeconds: 60, retentionSeconds: 86_400),
        TierSpec(bucketSeconds: 600, retentionSeconds: 259_200)
    ]
    public var maxKeysPerKind = 100_000
    public var maxKeysPerBucket = 50_000
    public var maxConnections = 50_000
    public var maxHiddenDigests = 200_000
    public var maxRules = 100_000
    /// Closed (or stale) connection detail and hidden digests older than this are dropped.
    public var connectionRetentionSeconds: Int64 = 259_200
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
            guard t.bucketSeconds > 0, t.retentionSeconds >= t.bucketSeconds, t.retentionSeconds % t.bucketSeconds == 0,
                t.retentionSeconds / t.bucketSeconds <= 100_000
            else { throw TrafficStatsError.invalidConfiguration("tier \(i) shape") }
            if i > 0 {
                let p = tiers[i - 1]
                guard t.bucketSeconds > p.bucketSeconds, t.bucketSeconds % p.bucketSeconds == 0, t.retentionSeconds > p.retentionSeconds
                else { throw TrafficStatsError.invalidConfiguration("tier \(i) must be a coarser multiple with longer retention") }
            }
        }
        guard maxKeysPerKind >= 2, maxKeysPerKind < 1 << 28, maxKeysPerBucket >= 4, maxConnections > 0, maxHiddenDigests > 0,
            maxRules > 0, connectionRetentionSeconds > 0, maxFutureSkew >= 0, maxUsers > 0, maxUsers <= 1 << 20
        else { throw TrafficStatsError.invalidConfiguration("limits") }
    }
}

/// Which users a query covers. Non-administrative callers must always pass `.user(theirOwnUID)`:
/// `.all` is the administrator view, and it is the default only so that single-user callers keep working.
public enum UserScope: Sendable, Equatable, Hashable {
    case all
    case user(UInt32)
}

// MARK: Query types

public enum RankMetric: Sendable { case totalBytes, bytesIn, bytesOut, connections }

public struct RankedEntry: Sendable, Equatable {
    public var name: String
    public var counters: Counters
}

public struct SeriesPoint: Sendable, Equatable {
    public var start: Int64
    public var counters: Counters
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
}

public struct ConnectionFilter: Sendable {
    public var codeIdentity: String?
    public var hostContains: String?
    public var domain: String?
    public var ruleID: String?
    public var outcome: Outcome?
    public var activeOnly: Bool?
    public var seenSince: Int64?
    public var seenUntil: Int64?
    public var minTotalBytes: UInt64?
    public init() {}
}

public enum ConnectionSort: Sendable { case lastSeenDescending, totalBytesDescending, firstSeenAscending }
