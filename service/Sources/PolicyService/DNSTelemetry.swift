import Foundation
import ProcessIdentityBoundary

// DNS dashboard and log backend. Original design on top of vendor evidence (private research notes section 2):
// the vendor's network extension sends metrics and log-entry blobs to its daemon (`sendDNSEncryptionMetricsData:`,
// `sendDNSEncryptionLogEntriesData:`), which forwards them to every connected client and stores nothing. Here:
//
//   proxy provider --sendDNSMetrics / sendDNSLogEntries (provider role)--> DNSTelemetryHub (memory only)
//   agent clients  <--dnsDidUpdate push (after subscribeToDNS)-----------  DNSTelemetryHub
//   agent clients  --dnsMetrics / dnsLog(filter, limit)------------------> DNSTelemetryHub
//
// Field names of the metrics follow the keys recovered from the vendor's main app where they map onto what this proxy knows
// (`summaryMetrics`, `primaryResolverMetrics`, `secondaryResolverMetrics`, `exceptionResolverMetrics`; per resolver `creationDate`,
// `dnsProtocol`, `completionCount`, `successCount`, `secondaryUsageCount`, `lastCompletionDate`, `lastError`, `consecutiveOutcomeCount`,
// `averageResponseTime`, `runningCount`, `abortionCount`, `transportMetrics`). Vendor keys without an equivalent here (connection reuse,
// last used interface) are left out rather than invented. Everything else is our own.

// MARK: Provider -> service

/// What the proxy knows about the connection to a resolver. Only facts the resolver package exposes.
public struct DNSTransportMetrics: Codable, Equatable, Sendable {
    /// For DoH: "HTTP/2". Nil for the other protocols.
    public var httpVersion: String?
    public var remoteEndpoint: String?
    public init(httpVersion: String? = nil, remoteEndpoint: String? = nil) {
        self.httpVersion = httpVersion
        self.remoteEndpoint = remoteEndpoint
    }
}

/// One resolver card of the dashboard, over the metrics window.
public struct DNSResolverMetrics: Codable, Equatable, Sendable {
    public var creationDate: Date
    /// "host:port" or the DoH URL.
    public var endpoint: String?
    /// udp, tcp, tls, https or quic.
    public var dnsProtocol: String?
    public var serverName: String?
    /// Queries that finished through this resolver in the window (successes plus failures).
    public var completionCount: Int
    public var successCount: Int
    public var failureCount: Int
    /// Answers that came from the secondary resolver instead of the primary (failover).
    public var secondaryUsageCount: Int
    public var lastCompletionDate: Date?
    public var lastError: String?
    public var lastErrorDate: Date?
    /// How many outcomes in a row had the same result as the last one (`lastOutcomeSucceeded`).
    public var consecutiveOutcomeCount: Int
    public var lastOutcomeSucceeded: Bool?
    /// Seconds, over successful completions in the window.
    public var averageResponseTime: Double?
    public var maximumResponseTime: Double?
    /// Queries in flight now.
    public var runningCount: Int
    /// Queries cancelled before they finished.
    public var abortionCount: Int
    public var transportMetrics: DNSTransportMetrics?
    public init(
        creationDate: Date, endpoint: String? = nil, dnsProtocol: String? = nil, serverName: String? = nil, completionCount: Int = 0, successCount: Int = 0,
        failureCount: Int = 0,
        secondaryUsageCount: Int = 0, lastCompletionDate: Date? = nil, lastError: String? = nil, lastErrorDate: Date? = nil, consecutiveOutcomeCount: Int = 0,
        lastOutcomeSucceeded: Bool? = nil, averageResponseTime: Double? = nil, maximumResponseTime: Double? = nil, runningCount: Int = 0,
        abortionCount: Int = 0,
        transportMetrics: DNSTransportMetrics? = nil
    ) {
        self.creationDate = creationDate
        self.endpoint = endpoint
        self.dnsProtocol = dnsProtocol
        self.serverName = serverName
        self.completionCount = completionCount
        self.successCount = successCount
        self.failureCount = failureCount
        self.secondaryUsageCount = secondaryUsageCount
        self.lastCompletionDate = lastCompletionDate
        self.lastError = lastError
        self.lastErrorDate = lastErrorDate
        self.consecutiveOutcomeCount = consecutiveOutcomeCount
        self.lastOutcomeSucceeded = lastOutcomeSucceeded
        self.averageResponseTime = averageResponseTime
        self.maximumResponseTime = maximumResponseTime
        self.runningCount = runningCount
        self.abortionCount = abortionCount
        self.transportMetrics = transportMetrics
    }
}

/// "System Summary" card: everything the proxy handled in the window, whichever resolver took it.
public struct DNSSummaryMetrics: Codable, Equatable, Sendable {
    public var creationDate: Date
    /// The window the counts cover; the dashboard says "the last 2 minutes".
    public var windowSeconds: Int
    public var queryCount: Int
    public var answeredCount: Int
    /// SERVFAIL replies: resolver timeout or failure.
    public var failureCount: Int
    public var formatErrorCount: Int
    public var refusedCount: Int
    public var notImplementedCount: Int
    public var droppedCount: Int
    /// UDP answers replaced by a truncation stub so the client retries over TCP.
    public var truncatedCount: Int
    public var abortionCount: Int
    public var runningCount: Int
    public var averageResponseTime: Double?
    /// Queries per route: exception (unencrypted, by domain), profile (the active profile's setting), base.
    public var exceptionRouteCount: Int
    public var profileRouteCount: Int
    public var baseRouteCount: Int
    /// Queries per resolver protocol (udp, tcp, tls, https, quic) that were actually answered.
    public var queriesByProtocol: [String: Int]
    public var lastCompletionDate: Date?
    /// Queries the proxy answered itself because a deny rule blocks the name (outcome `blocked`). Added 28 October 2026; nil from an older proxy.
    public var blockedCount: Int?
    public init(
        creationDate: Date, windowSeconds: Int = 120, queryCount: Int = 0, answeredCount: Int = 0, failureCount: Int = 0, formatErrorCount: Int = 0,
        refusedCount: Int = 0,
        notImplementedCount: Int = 0, droppedCount: Int = 0, truncatedCount: Int = 0, abortionCount: Int = 0, runningCount: Int = 0,
        averageResponseTime: Double? = nil,
        exceptionRouteCount: Int = 0, profileRouteCount: Int = 0, baseRouteCount: Int = 0, queriesByProtocol: [String: Int] = [:],
        lastCompletionDate: Date? = nil, blockedCount: Int? = nil
    ) {
        self.creationDate = creationDate
        self.windowSeconds = windowSeconds
        self.queryCount = queryCount
        self.answeredCount = answeredCount
        self.failureCount = failureCount
        self.formatErrorCount = formatErrorCount
        self.refusedCount = refusedCount
        self.notImplementedCount = notImplementedCount
        self.droppedCount = droppedCount
        self.truncatedCount = truncatedCount
        self.abortionCount = abortionCount
        self.runningCount = runningCount
        self.averageResponseTime = averageResponseTime
        self.exceptionRouteCount = exceptionRouteCount
        self.profileRouteCount = profileRouteCount
        self.baseRouteCount = baseRouteCount
        self.queriesByProtocol = queriesByProtocol
        self.lastCompletionDate = lastCompletionDate
        self.blockedCount = blockedCount
    }
}

/// What the proxy sends every couple of seconds. Same four keys as the vendor's metrics container.
public struct DNSMetricsReport: Codable, Equatable, Sendable {
    public var summaryMetrics: DNSSummaryMetrics
    public var primaryResolverMetrics: DNSResolverMetrics?
    public var secondaryResolverMetrics: DNSResolverMetrics?
    public var exceptionResolverMetrics: DNSResolverMetrics?
    public init(
        summaryMetrics: DNSSummaryMetrics, primaryResolverMetrics: DNSResolverMetrics? = nil, secondaryResolverMetrics: DNSResolverMetrics? = nil,
        exceptionResolverMetrics: DNSResolverMetrics? = nil
    ) {
        self.summaryMetrics = summaryMetrics
        self.primaryResolverMetrics = primaryResolverMetrics
        self.secondaryResolverMetrics = secondaryResolverMetrics
        self.exceptionResolverMetrics = exceptionResolverMetrics
    }
}

/// Message kinds. The first three are the vendor's `LSDNSLogEntry` kinds that map onto this proxy; the others are ours.
public enum DNSLogOutcome: String, Codable, CaseIterable, Sendable {
    /// Vendor `requestCompletion`: an answer was delivered (any response code, NXDOMAIN included).
    case answered
    /// A UDP answer too large for the client was replaced by a truncation stub (the client retries over TCP).
    case truncated
    /// Vendor `timeout`: the resolver did not answer in time.
    case timeout
    /// Resolver failure or an answer that did not match the question (SERVFAIL).
    case serverFailure
    /// Vendor `couldNotCreateLookup` family: no resolver available (for example the system resolver while the OS reports none).
    case noResolver
    case formatError, notImplemented, refused, dropped, cancelled
    /// Clone only (added 28 October 2026): the proxy answered the name itself (0.0.0.0, ::, or no data) because a deny rule blocks it; nothing
    /// was sent to a resolver. `DNSLogRecord.ruleID` and `groupID` say which rule. Older readers cannot decode this raw value.
    case blocked
    public var isError: Bool {
        switch self {
        case .answered, .truncated, .blocked: false
        default: true
        }
    }
    /// A raw value from a newer writer decodes as `dropped` instead of failing the whole batch or push.
    public init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = DNSLogOutcome(rawValue: raw) ?? .dropped
    }
}

public enum DNSResolverRole: String, Codable, Sendable { case primary, secondary, exception, none }

/// One query as the proxy saw it. Sent by the provider in a batch.
public struct DNSLogRecord: Codable, Equatable, Sendable {
    public var time: Date
    /// Audit token of the process that asked. The service resolves it to executable and user; no path or UID is accepted from the provider.
    public var appAuditToken: Data?
    public var name: String
    /// "A", "AAAA", "HTTPS", ... or "TYPE123".
    public var queryType: String
    public var outcome: DNSLogOutcome
    public var resolverRole: DNSResolverRole
    /// "host:port" of the resolver that answered (or that was tried).
    public var resolver: String?
    /// udp, tcp, tls, https or quic: the protocol towards the resolver.
    public var dnsProtocol: String?
    /// "udp" or "tcp": how the client asked.
    public var channel: String
    /// exception, profile or base.
    public var route: String
    public var responseCode: Int?
    public var answerSummary: String?
    public var message: String?
    public var latencyMilliseconds: Double?
    public var usedSecondary: Bool
    /// For outcome `blocked`: the rule (and its group) that blocked the name, as the service reported it. nil otherwise and from older proxies.
    public var ruleID: String?
    public var groupID: String?
    public init(
        time: Date, appAuditToken: Data? = nil, name: String, queryType: String, outcome: DNSLogOutcome, resolverRole: DNSResolverRole = .none,
        resolver: String? = nil, dnsProtocol: String? = nil,
        channel: String = "udp", route: String = "base", responseCode: Int? = nil, answerSummary: String? = nil, message: String? = nil,
        latencyMilliseconds: Double? = nil, usedSecondary: Bool = false,
        ruleID: String? = nil, groupID: String? = nil
    ) {
        self.ruleID = ruleID
        self.groupID = groupID
        self.time = time
        self.appAuditToken = appAuditToken
        self.name = name
        self.queryType = queryType
        self.outcome = outcome
        self.resolverRole = resolverRole
        self.resolver = resolver
        self.dnsProtocol = dnsProtocol
        self.channel = channel
        self.route = route
        self.responseCode = responseCode
        self.answerSummary = answerSummary
        self.message = message
        self.latencyMilliseconds = latencyMilliseconds
        self.usedSecondary = usedSecondary
    }
}

public struct DNSLogBatch: Codable, Equatable, Sendable {
    public static let maximumEntries = 256
    public var entries: [DNSLogRecord]
    public init(entries: [DNSLogRecord]) { self.entries = entries }
}

/// Answer to both provider calls. `loggingActive` is the on-demand switch (vendor `isDNSEncryptionLoggingActive`): the proxy
/// only produces log records while someone is watching or has asked recently.
public struct DNSTelemetryAck: Codable, Equatable, Sendable {
    public var loggingActive: Bool
    public var accepted: Int
    public init(loggingActive: Bool, accepted: Int) {
        self.loggingActive = loggingActive
        self.accepted = accepted
    }
}

// MARK: Service -> agents

/// A log entry as clients see it: the provider's record plus the service's facts.
public struct DNSLogEntry: Codable, Equatable, Sendable {
    /// 1, 2, ... in arrival order for the lifetime of the service process.
    public var sequence: UInt64
    public var time: Date
    public var name: String
    public var queryType: String
    public var outcome: DNSLogOutcome
    public var resolverRole: DNSResolverRole
    public var resolver: String?
    public var dnsProtocol: String?
    public var channel: String
    public var route: String
    public var responseCode: Int?
    public var answerSummary: String?
    public var message: String?
    public var latencyMilliseconds: Double?
    public var usedSecondary: Bool
    /// Executable path resolved by the service from the audit token; nil when it could not be resolved.
    public var process: String?
    /// Whose query it was; nil when unresolved. Entries of other users are not shown to a viewer (see `DNSTelemetryHub.query`).
    public var userID: UInt32?
    /// For outcome `blocked`: the blocking rule and its group. nil otherwise and in entries from older services.
    public var ruleID: String? = nil
    public var groupID: String? = nil
}

public struct DNSMetricsSnapshot: Codable, Equatable, Sendable {
    /// Nil until the proxy has reported.
    public var report: DNSMetricsReport?
    /// Service clock time of the last report.
    public var receivedAt: Date?
    /// True when the last report is older than `DNSTelemetryHub.staleAfter` (the proxy stopped or the channel broke).
    public var stale: Bool
    public var loggingActive: Bool
}

public struct DNSLogFilter: Codable, Equatable, Sendable {
    /// Entries with a larger sequence only (catch-up after a push gap, or `-f` style following).
    public var afterSequence: UInt64? = nil
    public var since: Date? = nil
    public var until: Date? = nil
    public var nameContains: String? = nil
    /// Substring of the executable path.
    public var processContains: String? = nil
    /// Substring of the resolver, its protocol or its role.
    public var resolverContains: String? = nil
    public var outcome: DNSLogOutcome? = nil
    public var errorsOnly: Bool? = nil
    /// Honoured only for an administrator, and only while "Hide my connections from other users" is off.
    public var includeOtherUsers: Bool? = nil
    public init() {}
}

public struct DNSLogResult: Codable, Equatable, Sendable {
    /// Ascending by sequence.
    public var entries: [DNSLogEntry]
    /// Highest sequence the service has handed out (a cursor for `afterSequence`).
    public var lastSequence: UInt64
    /// Entries between the cursor and the oldest kept one that were pushed out of the buffer.
    public var missed: UInt64
    public var loggingActive: Bool
    /// Buffer capacity.
    public var capacity: Int
}

public struct DNSSubscription: Codable, Equatable, Sendable {
    public var metrics: Bool
    public var log: Bool
    public var includeOtherUsers: Bool? = nil
    public init(metrics: Bool = true, log: Bool = true, includeOtherUsers: Bool? = nil) {
        self.metrics = metrics
        self.log = log
        self.includeOtherUsers = includeOtherUsers
    }
}

public struct DNSSubscriptionReply: Codable, Equatable, Sendable {
    public var metrics: DNSMetricsSnapshot
    public var lastLogSequence: UInt64
    public var capacity: Int
}

/// Pushed to subscribed clients through `AgentChangeReceiver.dnsDidUpdate(payload:)`.
public struct DNSPush: Codable, Equatable, Sendable {
    /// Counts the pushes sent by the hub.
    public var sequence: UInt64
    public var metrics: DNSMetricsSnapshot?
    /// New entries this client may see (already filtered), ascending.
    public var entries: [DNSLogEntry]
    /// The hub's last log sequence before this push and after it. A client whose last seen `lastLogSequence` differs from `previousLogSequence`
    /// missed a push and catches up with `dnsLog(afterSequence:)`.
    public var previousLogSequence: UInt64
    public var lastLogSequence: UInt64
}

// MARK: Process resolution

/// What the service learns about the process behind an audit token.
public struct DNSProcessInfo: Equatable, Sendable {
    public var path: String?
    public var userID: UInt32
    public init(path: String?, userID: UInt32) {
        self.path = path
        self.userID = userID
    }
}
public protocol DNSProcessResolving: Sendable {
    func resolve(_ token: Data) -> DNSProcessInfo?
}

/// Production resolver: the kernel-attested identity of the token, cached briefly because one process asks many questions.
public final class AuditDNSProcessResolver: DNSProcessResolving, @unchecked Sendable {
    private let lock = NSLock()
    private var cache: [Data: (info: DNSProcessInfo?, at: Date)] = [:]
    private let lifetime: TimeInterval, limit: Int
    private let clock: @Sendable () -> Date
    public init(lifetime: TimeInterval = 30, limit: Int = 512, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.lifetime = lifetime
        self.limit = limit
        self.clock = clock
    }
    public func resolve(_ token: Data) -> DNSProcessInfo? {
        guard token.count == AuditProcessIdentity.auditTokenByteCount else { return nil }
        let now = clock()
        if let hit = lock.withLock({ cache[token] }), now.timeIntervalSince(hit.at) < lifetime { return hit.info }
        let identity = try? AuditProcessIdentity.resolveTrustedAuditToken(token)
        let info = identity.map { DNSProcessInfo(path: $0.executablePath, userID: $0.subject.effectiveUserID) }
        lock.withLock {
            if cache.count >= limit { cache.removeAll() }
            cache[token] = (info, now)
        }
        return info
    }
}

// MARK: Hub

/// Memory-only holder of the latest metrics and a bounded ring of log entries. Nothing is written anywhere; a restart empties it.
public final class DNSTelemetryHub: @unchecked Sendable {
    public static let defaultCapacity = 2_000
    public typealias Deliver = @Sendable (Data) -> Void
    private struct Subscriber {
        let principal: AgentPrincipal
        let interest: DNSSubscription
        let othersAllowed: Bool
        let deliver: Deliver
    }

    private let lock = NSLock()
    private let clock: @Sendable () -> Date
    public let capacity: Int
    /// A report older than this is flagged stale.
    public let staleAfter: TimeInterval
    /// Logging stays on this long after the last `dnsLog` request, so a one-shot query can see the next entries.
    public let loggingKeepAlive: TimeInterval
    private var ring: [DNSLogEntry] = []
    private var nextSequence: UInt64 = 1
    private var report: DNSMetricsReport?
    private var reportAt: Date?
    private var subscribers: [UUID: Subscriber] = [:]
    private var lastLogRequest: Date?
    private var pushCount: UInt64 = 0
    private var othersHidden: @Sendable () async -> Bool = { true }
    /// Entries dropped because a record was invalid (too long, bad name). Written and read under `lock` (BUG-SVC-05).
    private var rejectedRecordCount = 0
    public var rejectedRecords: Int { lock.withLock { rejectedRecordCount } }

    public init(
        capacity: Int = DNSTelemetryHub.defaultCapacity, staleAfter: TimeInterval = 30, loggingKeepAlive: TimeInterval = 120,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        precondition(capacity > 0)
        self.capacity = capacity
        self.staleAfter = staleAfter
        self.loggingKeepAlive = loggingKeepAlive
        self.clock = clock
    }

    /// Whether "Hide my connections from other users" is on. Default: hidden (the safe answer) until the host sets it.
    public func setOthersHiddenProvider(_ provider: @escaping @Sendable () async -> Bool) { lock.withLock { othersHidden = provider } }

    public var subscriberCount: Int { lock.withLock { subscribers.count } }
    public var lastLogSequence: UInt64 { lock.withLock { nextSequence - 1 } }
    public var entryCount: Int { lock.withLock { ring.count } }

    /// On while a client is subscribed to the log or asked for it recently.
    public var loggingActive: Bool { lock.withLock { loggingActiveLocked(clock()) } }
    private func loggingActiveLocked(_ now: Date) -> Bool {
        if subscribers.values.contains(where: { $0.interest.log }) { return true }
        guard let last = lastLogRequest else { return false }
        return now.timeIntervalSince(last) < loggingKeepAlive
    }

    // MARK: Ingest

    public func ingestMetrics(_ value: DNSMetricsReport) async -> DNSTelemetryAck {
        let now = clock()
        let targets = lock.withLock { () -> (active: Bool, subscribers: [Subscriber]) in
            report = value
            reportAt = now
            return (loggingActiveLocked(now), subscribers.values.filter { $0.interest.metrics })
        }
        if !targets.subscribers.isEmpty {
            let snapshot = metricsSnapshot()
            for subscriber in targets.subscribers {
                deliver(
                    DNSPush(
                        sequence: nextPushSequence(), metrics: snapshot, entries: [], previousLogSequence: lastLogSequence, lastLogSequence: lastLogSequence),
                    to: subscriber)
            }
        }
        return DNSTelemetryAck(loggingActive: targets.active, accepted: 0)
    }

    /// Adds entries (already resolved by `makeEntries`) and pushes them to the subscribers allowed to see them.
    @discardableResult
    public func ingest(_ resolved: [(record: DNSLogRecord, process: DNSProcessInfo?)]) async -> DNSTelemetryAck {
        let hiddenProvider = lock.withLock { othersHidden }
        let hidden = await hiddenProvider()
        let now = clock()
        let (added, previous, last, targets, active) = lock.withLock { () -> ([DNSLogEntry], UInt64, UInt64, [Subscriber], Bool) in
            let previous = nextSequence - 1
            var added: [DNSLogEntry] = []
            for (record, process) in resolved {
                guard let entry = makeEntry(record, process: process, now: now) else {
                    rejectedRecordCount += 1
                    continue
                }
                ring.append(entry)
                added.append(entry)
            }
            if ring.count > capacity { ring.removeFirst(ring.count - capacity) }
            return (added, previous, nextSequence - 1, subscribers.values.filter { $0.interest.log }, loggingActiveLocked(now))
        }
        for subscriber in targets {
            let visible = added.filter { Self.visible($0, to: subscriber.principal.userID, includeOthers: subscriber.othersAllowed && !hidden) }
            guard !visible.isEmpty else { continue }
            deliver(DNSPush(sequence: nextPushSequence(), metrics: nil, entries: visible, previousLogSequence: previous, lastLogSequence: last), to: subscriber)
        }
        return DNSTelemetryAck(loggingActive: active, accepted: added.count)
    }

    /// Resolves audit tokens and ingests. Done off the lock: resolution can take a moment.
    @discardableResult
    public func ingest(_ records: [DNSLogRecord], resolver: any DNSProcessResolving) async -> DNSTelemetryAck {
        await ingest(records.map { record in (record, record.appAuditToken.flatMap { resolver.resolve($0) }) })
    }

    private static func clip(_ text: String?, _ limit: Int) -> String? {
        guard let text else { return nil }
        let scalars = text.unicodeScalars.map { $0.value < 0x20 || $0.value == 0x7f ? "?" : String($0) }.joined()
        return scalars.count <= limit ? scalars : String(scalars.prefix(limit))
    }
    private func makeEntry(_ record: DNSLogRecord, process: DNSProcessInfo?, now: Date) -> DNSLogEntry? {
        guard !record.name.isEmpty, record.name.utf8.count <= 1_024, record.queryType.utf8.count <= 16, record.channel.utf8.count <= 8,
            record.route.utf8.count <= 16
        else { return nil }
        // The provider is trusted for facts about DNS, not for time: an entry cannot be dated in the future or long ago.
        let time = min(now, max(record.time, now.addingTimeInterval(-3_600)))
        var entry = DNSLogEntry(
            sequence: nextSequence, time: time, name: Self.clip(record.name, 253) ?? "", queryType: Self.clip(record.queryType, 16) ?? "?",
            outcome: record.outcome,
            resolverRole: record.resolverRole, resolver: Self.clip(record.resolver, 300), dnsProtocol: Self.clip(record.dnsProtocol, 8),
            channel: Self.clip(record.channel, 8) ?? "udp",
            route: Self.clip(record.route, 16) ?? "base", responseCode: record.responseCode.map { max(0, min($0, 4095)) },
            answerSummary: Self.clip(record.answerSummary, 400),
            message: Self.clip(record.message, 300),
            latencyMilliseconds: record.latencyMilliseconds.flatMap { $0.isFinite && $0 >= 0 ? min($0, 600_000) : nil },
            usedSecondary: record.usedSecondary, process: Self.clip(process?.path, 1_024), userID: process?.userID,
            ruleID: record.outcome == .blocked ? Self.clip(record.ruleID, 200) : nil, groupID: record.outcome == .blocked ? Self.clip(record.groupID, 200) : nil
        )
        entry.sequence = nextSequence
        nextSequence += 1
        return entry
    }

    // MARK: Queries

    public func metricsSnapshot() -> DNSMetricsSnapshot {
        let now = clock()
        return lock.withLock {
            DNSMetricsSnapshot(
                report: report, receivedAt: reportAt, stale: reportAt.map { now.timeIntervalSince($0) > staleAfter } ?? true,
                loggingActive: loggingActiveLocked(now))
        }
    }

    static func visible(_ entry: DNSLogEntry, to viewer: UInt32, includeOthers: Bool) -> Bool {
        if includeOthers { return true }
        // An entry whose process could not be resolved belongs to nobody the viewer can prove, so only the "others" view shows it.
        return entry.userID == viewer
    }

    /// - Parameter includeOthers: the caller has already decided that the viewer may see other users' entries.
    /// - Parameter limit: 1...1000. Without `afterSequence` the newest `limit` matches; with it the oldest `limit` after the cursor.
    public func query(_ filter: DNSLogFilter, limit: Int, viewer: UInt32, includeOthers: Bool, noteRequest: Bool = true) throws -> DNSLogResult {
        guard (1...1_000).contains(limit) else { throw ServiceReplyError.invalid("Limit must be 1...1000") }
        let now = clock()
        let name = filter.nameContains?.lowercased()
        let process = filter.processContains?.lowercased()
        let resolver = filter.resolverContains?.lowercased()
        return lock.withLock {
            if noteRequest { lastLogRequest = now }
            let cursor = filter.afterSequence ?? 0
            let oldest = ring.first?.sequence ?? nextSequence
            var matches: [DNSLogEntry] = []
            let wantsOldestFirst = filter.afterSequence != nil
            // Walked in place: a copy of the whole ring (up to the capacity of entries) per request is not needed to read it backwards.
            let source = wantsOldestFirst ? AnySequence(ring) : AnySequence(ring.reversed())
            for entry in source {
                if entry.sequence <= cursor { if wantsOldestFirst { continue } else { break } }
                guard Self.visible(entry, to: viewer, includeOthers: includeOthers) else { continue }
                if let since = filter.since, entry.time < since { continue }
                if let until = filter.until, entry.time > until { continue }
                if let name, !entry.name.lowercased().contains(name) { continue }
                if let process, !(entry.process?.lowercased().contains(process) ?? false) { continue }
                if let resolver,
                    !([entry.resolver, entry.dnsProtocol, entry.resolverRole.rawValue].compactMap { $0 }.contains { $0.lowercased().contains(resolver) })
                {
                    continue
                }
                if let outcome = filter.outcome, entry.outcome != outcome { continue }
                if filter.errorsOnly == true, !entry.outcome.isError { continue }
                matches.append(entry)
                if matches.count == limit { break }
            }
            if !wantsOldestFirst { matches.reverse() }
            let missed: UInt64 = cursor + 1 < oldest ? oldest - cursor - 1 : 0
            return DNSLogResult(
                entries: matches, lastSequence: nextSequence - 1, missed: filter.afterSequence == nil ? 0 : missed, loggingActive: loggingActiveLocked(now),
                capacity: capacity)
        }
    }

    /// Empties the ring (tests; a restart does the same).
    public func clear() { lock.withLock { ring.removeAll() } }

    // MARK: Push

    @discardableResult
    public func subscribe(principal: AgentPrincipal, interest: DNSSubscription, othersAllowed: Bool, deliver: @escaping Deliver) -> UUID {
        let id = UUID()
        lock.withLock { subscribers[id] = Subscriber(principal: principal, interest: interest, othersAllowed: othersAllowed, deliver: deliver) }
        return id
    }
    public func unsubscribe(_ id: UUID) { lock.withLock { _ = subscribers.removeValue(forKey: id) } }

    private func nextPushSequence() -> UInt64 {
        lock.withLock {
            pushCount += 1
            return pushCount
        }
    }
    private func deliver(_ push: DNSPush, to subscriber: Subscriber) {
        if let data = try? ConfigurationWire.encoder.encode(push) { subscriber.deliver(data) }
    }
}
