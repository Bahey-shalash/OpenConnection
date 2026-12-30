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

// MARK: Vocabularies

/// The protocol towards a resolver (`DNSResolverMetrics.dnsProtocol`, `DNSLogRecord.dnsProtocol`, `DNSObservationEnvelope.resolverTransport`).
public enum DNSResolverTransport: WireVocabulary {
    case udp, tcp, tls, https, quic
    case unknown(String)
    public static let known: [DNSResolverTransport] = [.udp, .tcp, .tls, .https, .quic]
    public var rawValue: String {
        switch self {
        case .udp: "udp"
        case .tcp: "tcp"
        case .tls: "tls"
        case .https: "https"
        case .quic: "quic"
        case .unknown(let text): text
        }
    }
}

/// How the client sent its query to the proxy.
public enum DNSQueryChannel: WireVocabulary {
    case udp, tcp
    case unknown(String)
    public static let known: [DNSQueryChannel] = [.udp, .tcp]
    public var rawValue: String {
        switch self {
        case .udp: "udp"
        case .tcp: "tcp"
        case .unknown(let text): text
        }
    }
}

/// Which configured resolver a query was sent to: a domain exception (unencrypted), the active profile's setting, or the base one.
public enum DNSQueryRoute: WireVocabulary {
    case exception, profile, base
    case unknown(String)
    public static let known: [DNSQueryRoute] = [.exception, .profile, .base]
    public var rawValue: String {
        switch self {
        case .exception: "exception"
        case .profile: "profile"
        case .base: "base"
        case .unknown(let text): text
        }
    }
}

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
    public var dnsProtocol: DNSResolverTransport?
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
        creationDate: Date, endpoint: String? = nil, dnsProtocol: DNSResolverTransport? = nil, serverName: String? = nil, completionCount: Int = 0,
        successCount: Int = 0,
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
    @RequestVersion public var version = WireVersion.provider
    public var summaryMetrics: DNSSummaryMetrics
    public var primaryResolverMetrics: DNSResolverMetrics?
    public var secondaryResolverMetrics: DNSResolverMetrics?
    public var exceptionResolverMetrics: DNSResolverMetrics?
    /// The fingerprint of the settings the proxy runs with (`DNSProxySettings.fingerprint`), so nobody has to infer them from what was sent to
    /// it. nil from an older proxy.
    public var settingsFingerprint: String?
    /// The last `DNSTelemetryAck.blockingRevision` the proxy acted on: from this report on it answers by that state of the rules. nil before the
    /// first one and from an older proxy.
    public var followedBlockingRevision: String?
    public init(
        summaryMetrics: DNSSummaryMetrics, primaryResolverMetrics: DNSResolverMetrics? = nil, secondaryResolverMetrics: DNSResolverMetrics? = nil,
        exceptionResolverMetrics: DNSResolverMetrics? = nil, settingsFingerprint: String? = nil, followedBlockingRevision: String? = nil
    ) {
        self.summaryMetrics = summaryMetrics
        self.primaryResolverMetrics = primaryResolverMetrics
        self.secondaryResolverMetrics = secondaryResolverMetrics
        self.exceptionResolverMetrics = exceptionResolverMetrics
        self.settingsFingerprint = settingsFingerprint
        self.followedBlockingRevision = followedBlockingRevision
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
    /// was sent to a resolver. `DNSLogRecord.ruleID` and `groupID` say which rule. Older readers show it as `dropped`.
    case blocked
    public var isError: Bool {
        switch self {
        case .answered, .truncated, .blocked: false
        default: true
        }
    }
    /// A raw value from a newer writer decodes as `dropped`, which counts as an error, instead of failing the whole batch or push. Better one
    /// query shown as failed while two builds overlap during an update than none shown at all.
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
    /// The protocol towards the resolver.
    public var dnsProtocol: DNSResolverTransport?
    /// How the client asked.
    public var channel: DNSQueryChannel
    public var route: DNSQueryRoute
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
        resolver: String? = nil, dnsProtocol: DNSResolverTransport? = nil,
        channel: DNSQueryChannel = .udp, route: DNSQueryRoute = .base, responseCode: Int? = nil, answerSummary: String? = nil, message: String? = nil,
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
    @RequestVersion public var version = WireVersion.provider
    public static let maximumEntries = 256
    public var entries: [DNSLogRecord]
    public init(entries: [DNSLogRecord]) { self.entries = entries }
}

/// Answer to both provider calls. `loggingActive` is the on-demand switch (vendor `isDNSEncryptionLoggingActive`): the proxy
/// only produces log records while someone is watching or has asked recently.
public struct DNSTelemetryAck: Codable, Equatable, Sendable {
    public var loggingActive: Bool
    public var accepted: Int
    /// In the answer to metrics (added 29 December 2026): changes whenever the service may answer a block question differently than before,
    /// also with a restart of the service. The proxy then forgets the answers it keeps and repeats the value
    /// in its next report (`followedBlockingRevision`). Nothing else is to be read from it.
    public var blockingRevision: String?
    /// In the answer to metrics (added 30 December 2026): whether anybody looks at them. If not, the proxy sends the next ones when the service
    /// calls for them (`ProviderRPC.nextDNSState`). nil from a service that cannot call, which gets them every two seconds.
    public var isWatched: Bool?
    public init(loggingActive: Bool, accepted: Int, blockingRevision: String? = nil, isWatched: Bool? = nil) {
        self.loggingActive = loggingActive
        self.accepted = accepted
        self.blockingRevision = blockingRevision
        self.isWatched = isWatched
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
    public var dnsProtocol: DNSResolverTransport?
    public var channel: DNSQueryChannel
    public var route: DNSQueryRoute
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
    public init(
        sequence: UInt64, time: Date, name: String, queryType: String, outcome: DNSLogOutcome, resolverRole: DNSResolverRole, resolver: String? = nil,
        dnsProtocol: DNSResolverTransport? = nil, channel: DNSQueryChannel, route: DNSQueryRoute, responseCode: Int? = nil, answerSummary: String? = nil,
        message: String? = nil, latencyMilliseconds: Double? = nil, usedSecondary: Bool, process: String? = nil, userID: UInt32? = nil, ruleID: String? = nil,
        groupID: String? = nil
    ) {
        self.sequence = sequence
        self.time = time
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
        self.process = process
        self.userID = userID
        self.ruleID = ruleID
        self.groupID = groupID
    }
}

public struct DNSMetricsSnapshot: Codable, Equatable, Sendable {
    /// Nil until the proxy has reported.
    public var report: DNSMetricsReport?
    /// Service clock time of the last report.
    public var receivedAt: Date?
    /// True when the last report is older than `DNSTelemetryHub.staleAfter` (the proxy stopped or the channel broke).
    public var stale: Bool
    public var loggingActive: Bool
    public init(report: DNSMetricsReport? = nil, receivedAt: Date? = nil, stale: Bool, loggingActive: Bool) {
        self.report = report
        self.receivedAt = receivedAt
        self.stale = stale
        self.loggingActive = loggingActive
    }
}

public struct DNSLogFilter: Codable, Equatable, Sendable {
    @RequestVersion public var version = WireVersion.agent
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
    public init(entries: [DNSLogEntry], lastSequence: UInt64, missed: UInt64, loggingActive: Bool, capacity: Int) {
        self.entries = entries
        self.lastSequence = lastSequence
        self.missed = missed
        self.loggingActive = loggingActive
        self.capacity = capacity
    }
}

public struct DNSSubscription: Codable, Equatable, Sendable {
    @RequestVersion public var version = WireVersion.agent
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
    public init(metrics: DNSMetricsSnapshot, lastLogSequence: UInt64, capacity: Int) {
        self.metrics = metrics
        self.lastLogSequence = lastLogSequence
        self.capacity = capacity
    }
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
    public init(sequence: UInt64, metrics: DNSMetricsSnapshot? = nil, entries: [DNSLogEntry], previousLogSequence: UInt64, lastLogSequence: UInt64) {
        self.sequence = sequence
        self.metrics = metrics
        self.entries = entries
        self.previousLogSequence = previousLogSequence
        self.lastLogSequence = lastLogSequence
    }
}
