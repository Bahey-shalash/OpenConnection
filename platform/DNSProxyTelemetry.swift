import Clocks
import Foundation
import PolicyCore
import PolicyWire
import DNSResolver

// DNS dashboard and log producer. Original design; the vendor's equivalent is the network extension sending metrics and log
// entries to its daemon (private research notes section 2). Nothing here is stored: the collector keeps
// the last two minutes of query records in memory, and the reporter pushes snapshots and (on demand) log records to the service.
// Wire types and the service-side ring buffer are in ../service/Sources/PolicyService/DNSTelemetry.swift.

/// Where a route sent the query. Carried with the answer, or with the failure, so the telemetry can say which card it belongs to.
struct DNSRouteInfo: Equatable, Sendable {
    let reason: DNSRouteReason
    /// True for an exception server or the system resolver chosen by an exception or a "disable in profile" setting.
    let unencrypted: Bool
    let primary: ResolverEndpoint?
    let secondary: ResolverEndpoint?
}

/// An upstream failure that remembers its route. The handler unwraps it before deciding what the failure means.
struct DNSUpstreamFailure: Error {
    let underlying: any Error
    let route: DNSRouteInfo?
    static func unwrap(_ error: any Error) -> (error: any Error, route: DNSRouteInfo?) {
        if let failure = error as? DNSUpstreamFailure { return (failure.underlying, failure.route) }
        return (error, nil)
    }
}

/// Everything the handler learned about one query.
struct DNSQueryEvent: Sendable {
    var time: Date
    var duration: TimeInterval
    var token: Data?
    var name: String
    var queryType: String
    var channel: DNSChannel
    var outcome: DNSLogOutcome
    var route: DNSRouteInfo?
    var endpoint: ResolverEndpoint?
    var usedSecondary = false
    var responseCode: Int?
    var answerSummary: String?
    var message: String?
    /// For `.blocked`: the rule and group that blocked the name.
    var ruleID: String?
    var groupID: String?
}

protocol DNSTelemetryRecording: Sendable {
    func queryBegan()
    func queryEnded(_ event: DNSQueryEvent)
}

/// Text helpers for log entries.
enum DNSDescribe {
    static func typeName(_ type: UInt16) -> String {
        switch type {
        case 1: return "A"
        case 2: return "NS"
        case 5: return "CNAME"
        case 6: return "SOA"
        case 12: return "PTR"
        case 15: return "MX"
        case 16: return "TXT"
        case 28: return "AAAA"
        case 33: return "SRV"
        case 64: return "SVCB"
        case 65: return "HTTPS"
        case 255: return "ANY"
        default: return "TYPE\(type)"
        }
    }
    static func rcodeName(_ code: UInt16) -> String {
        switch code {
        case 0: return "NOERROR"
        case 1: return "FORMERR"
        case 2: return "SERVFAIL"
        case 3: return "NXDOMAIN"
        case 4: return "NOTIMP"
        case 5: return "REFUSED"
        default: return "RCODE\(code)"
        }
    }
    /// Dotted name; bytes that are not letters, digits, hyphen or underscore become `\DDD` so a log line cannot be forged.
    static func name(_ name: DNSName) -> String {
        if name.labels.isEmpty { return "." }
        return name.labels.map { label in
            label.map { byte -> String in
                (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || byte == 45 || byte == 95
                    ? String(UnicodeScalar(byte)) : String(format: "\\%03d", byte)
            }.joined()
        }.joined(separator: ".")
    }
    /// "A 192.0.2.1, CNAME cdn.example (+2 more)", at most four records.
    static func answers(_ message: DNSMessage) -> String? {
        guard !message.answers.isEmpty else { return nil }
        var parts: [String] = []
        for record in message.answers.prefix(4) {
            switch record.value {
            case .address(let address): parts.append("\(typeName(record.type)) \(address)")
            case .cname(let target): parts.append("CNAME \(Self.name(target))")
            default: parts.append(typeName(record.type))
            }
        }
        let extra = message.answers.count - parts.count
        return parts.joined(separator: ", ") + (extra > 0 ? " (+\(extra) more)" : "")
    }
    static func endpoint(_ endpoint: ResolverEndpoint) -> String {
        if endpoint.kind == .https, let url = endpoint.url { return url.absoluteString }
        return endpoint.host.contains(":") ? "[\(endpoint.host)]:\(endpoint.port)" : "\(endpoint.host):\(endpoint.port)"
    }
    /// Failure category without any system error text.
    static func failure(_ error: any Error) -> (outcome: DNSLogOutcome, message: String) {
        if let routing = error as? DNSRoutingError, routing == .noSystemResolver { return (.noResolver, "no system resolver available") }
        guard let resolver = error as? ResolverError else { return (.serverFailure, "resolver failure") }
        switch resolver {
        case .timeout: return (.timeout, "resolver timed out")
        case .responseMismatch, .truncatedResponse, .invalidFrame, .oversizedMessage, .contentType: return (.serverFailure, "invalid answer from the resolver")
        case .invalidCertificate, .trustFailure, .pinMismatch: return (.serverFailure, "resolver authentication failed")
        case .httpStatus(let status): return (.serverFailure, "HTTP status \(status)")
        case .allResolversFailed: return (.serverFailure, "all resolvers failed")
        case .invalidEndpoint: return (.noResolver, "resolver configuration invalid")
        case .redirectDenied: return (.serverFailure, "redirect refused")
        case .transport, .invalidQuery, .cancelled: return (.serverFailure, "resolver unreachable")
        }
    }
}

/// Rolling two-minute statistics plus an on-demand buffer of log records. Thread-safe; every call is cheap.
final class DNSTelemetryCollector: DNSTelemetryRecording, @unchecked Sendable {
    static let windowSeconds = 120
    static let recordLimit = 20_000
    static let pendingLimit = 512

    private struct Stored {
        let end: Date
        let role: DNSResolverRole
        let event: DNSQueryEvent
    }
    private struct Lifetime {
        var lastCompletion: Date?
        var lastError: String?
        var lastErrorDate: Date?
        var lastSucceeded: Bool?
        var streak = 0
        var endpoint: ResolverEndpoint?
    }
    private let lock = NSLock()
    private let clock: any WallClock
    private let created: Date
    private var records: [Stored] = []
    private var lifetime: [DNSResolverRole: Lifetime] = [:]
    private var running = 0
    private var pending: [DNSLogRecord] = []
    private var logging = false
    private var configured: (primary: ResolverEndpoint?, secondary: ResolverEndpoint?) = (nil, nil)
    private(set) var droppedLogRecords = 0

    init(clock: any WallClock = SystemClock()) {
        self.clock = clock
        created = clock.now()
    }

    /// The resolvers the settings name, so cards show their endpoint before the first query.
    func setConfigured(primary: ResolverEndpoint?, secondary: ResolverEndpoint?) {
        lock.withLock {
            configured = (primary, secondary)
            if lifetime[.primary]?.endpoint == nil { lifetime[.primary, default: Lifetime()].endpoint = primary }
            if lifetime[.secondary]?.endpoint == nil { lifetime[.secondary, default: Lifetime()].endpoint = secondary }
        }
    }
    var loggingActive: Bool { lock.withLock { logging } }
    func setLoggingActive(_ value: Bool) {
        lock.withLock {
            logging = value
            if !value { pending.removeAll() }
        }
    }
    var runningCount: Int { lock.withLock { running } }

    func queryBegan() { lock.withLock { running += 1 } }

    static func role(of event: DNSQueryEvent) -> DNSResolverRole {
        guard event.outcome != .formatError, event.outcome != .notImplemented, event.outcome != .refused, event.outcome != .dropped, event.outcome != .blocked
        else { return .none }
        if let route = event.route {
            if route.unencrypted { return .exception }
            return event.usedSecondary ? .secondary : .primary
        }
        return event.endpoint == nil ? .none : (event.usedSecondary ? .secondary : .primary)
    }

    func queryEnded(_ event: DNSQueryEvent) {
        let end = event.time.addingTimeInterval(event.duration)
        let role = Self.role(of: event)
        lock.withLock {
            running = max(0, running - 1)
            records.append(Stored(end: end, role: role, event: event))
            if records.count > Self.recordLimit { records.removeFirst(records.count - Self.recordLimit) }
            if role != .none {
                var life = lifetime[role] ?? Lifetime()
                let failed = Self.isFailure(event.outcome)
                if event.outcome != .cancelled {
                    life.lastCompletion = end
                    if life.lastSucceeded == !failed {
                        life.streak += 1
                    } else {
                        life.streak = 1
                        life.lastSucceeded = !failed
                    }
                    if failed {
                        life.lastError = event.message ?? event.outcome.rawValue
                        life.lastErrorDate = end
                    }
                }
                if let endpoint = event.endpoint ?? event.route?.primary { life.endpoint = endpoint }
                lifetime[role] = life
            }
            if logging {
                let record = DNSLogRecord(
                    time: event.time, appAuditToken: event.token, name: event.name, queryType: event.queryType, outcome: event.outcome, resolverRole: role,
                    resolver: (event.endpoint ?? event.route?.primary).map(DNSDescribe.endpoint),
                    dnsProtocol: ((event.endpoint ?? event.route?.primary)?.kind).map(DNSResolverTransport.init),
                    channel: event.channel == .datagram ? .udp : .tcp, route: Self.route(event.route?.reason), responseCode: event.responseCode,
                    answerSummary: event.answerSummary, message: event.message, latencyMilliseconds: event.duration * 1_000, usedSecondary: event.usedSecondary,
                    ruleID: event.ruleID, groupID: event.groupID)
                pending.append(record)
                if pending.count > Self.pendingLimit {
                    droppedLogRecords += pending.count - Self.pendingLimit
                    pending.removeFirst(pending.count - Self.pendingLimit)
                }
            }
        }
    }
    static func isFailure(_ outcome: DNSLogOutcome) -> Bool { outcome == .timeout || outcome == .serverFailure || outcome == .noResolver }
    static func route(_ reason: DNSRouteReason?) -> DNSQueryRoute {
        switch reason {
        case .exception?: return .exception
        case .profile?: return .profile
        default: return .base
        }
    }

    /// Takes up to `limit` pending log records.
    func takeLogRecords(limit: Int = DNSLogBatch.maximumEntries) -> [DNSLogRecord] {
        lock.withLock {
            let count = min(limit, pending.count)
            defer { pending.removeFirst(count) }
            return Array(pending.prefix(count))
        }
    }
    var pendingCount: Int { lock.withLock { pending.count } }

    // MARK: Snapshot

    func report(now: Date? = nil) -> DNSMetricsReport {
        let now = now ?? clock.now()
        let start = now.addingTimeInterval(-TimeInterval(Self.windowSeconds))
        return lock.withLock {
            let inWindow = records.filter { $0.end >= start }
            if inWindow.count < records.count { records = inWindow }
            var summary = DNSSummaryMetrics(creationDate: created, windowSeconds: Self.windowSeconds)
            summary.blockedCount = 0
            summary.queryCount = inWindow.count
            summary.runningCount = running
            var latencies: [Double] = []
            for item in inWindow {
                let event = item.event
                switch event.outcome {
                case .answered: summary.answeredCount += 1
                case .truncated:
                    summary.answeredCount += 1
                    summary.truncatedCount += 1
                case .timeout, .serverFailure, .noResolver: summary.failureCount += 1
                case .formatError: summary.formatErrorCount += 1
                case .refused: summary.refusedCount += 1
                case .notImplemented: summary.notImplementedCount += 1
                case .dropped: summary.droppedCount += 1
                case .cancelled: summary.abortionCount += 1
                case .blocked: summary.blockedCount = (summary.blockedCount ?? 0) + 1
                }
                switch event.route?.reason {
                case .exception?: summary.exceptionRouteCount += 1
                case .profile?: summary.profileRouteCount += 1
                case .base?: summary.baseRouteCount += 1
                case nil: break
                }
                if event.outcome == .answered || event.outcome == .truncated {
                    latencies.append(event.duration)
                    if let kind = event.endpoint?.kind.rawValue { summary.queriesByProtocol[kind, default: 0] += 1 }
                }
                if event.outcome != .cancelled { summary.lastCompletionDate = max(summary.lastCompletionDate ?? .distantPast, item.end) }
            }
            summary.averageResponseTime = latencies.isEmpty ? nil : latencies.reduce(0, +) / Double(latencies.count)
            func card(_ role: DNSResolverRole) -> DNSResolverMetrics? {
                let own = inWindow.filter { $0.role == role }
                let life = lifetime[role]
                let endpoint = life?.endpoint ?? (role == .primary ? configured.primary : role == .secondary ? configured.secondary : nil)
                guard !own.isEmpty || endpoint != nil || life?.lastCompletion != nil else { return nil }
                var metrics = DNSResolverMetrics(
                    creationDate: created, endpoint: endpoint.map(DNSDescribe.endpoint), dnsProtocol: endpoint.map { DNSResolverTransport($0.kind) },
                    serverName: endpoint?.serverName)
                var times: [Double] = []
                for item in own {
                    switch item.event.outcome {
                    case .cancelled: metrics.abortionCount += 1
                    case let outcome where Self.isFailure(outcome):
                        metrics.completionCount += 1
                        metrics.failureCount += 1
                    default:
                        metrics.completionCount += 1
                        metrics.successCount += 1
                        times.append(item.event.duration)
                    }
                    if item.event.usedSecondary { metrics.secondaryUsageCount += 1 }
                }
                // The secondary card is the failover path itself; the primary card reports how often the primary was passed over.
                if role == .primary {
                    metrics.secondaryUsageCount = inWindow.filter { $0.role == .secondary }.count
                }
                metrics.averageResponseTime = times.isEmpty ? nil : times.reduce(0, +) / Double(times.count)
                metrics.maximumResponseTime = times.max()
                metrics.lastCompletionDate = life?.lastCompletion
                metrics.lastError = life?.lastError
                metrics.lastErrorDate = life?.lastErrorDate
                metrics.consecutiveOutcomeCount = life?.streak ?? 0
                metrics.lastOutcomeSucceeded = life?.lastSucceeded
                if let endpoint {
                    metrics.transportMetrics = DNSTransportMetrics(
                        httpVersion: endpoint.kind == .https ? "HTTP/2" : nil, remoteEndpoint: DNSDescribe.endpoint(endpoint))
                }
                return metrics
            }
            return DNSMetricsReport(
                summaryMetrics: summary, primaryResolverMetrics: card(.primary), secondaryResolverMetrics: card(.secondary),
                exceptionResolverMetrics: card(.exception))
        }
    }
}

// MARK: Reporting

/// The channel to the service. `nil` means the service could not be reached; nothing is retried or queued beyond the collector's own bounds.
protocol DNSTelemetrySink: Sendable {
    func sendMetrics(_ report: DNSMetricsReport) async -> DNSTelemetryAck?
    func sendLogEntries(_ batch: DNSLogBatch) async -> DNSTelemetryAck?
}

/// Pushes the collector's snapshot every `interval` seconds and, while the service says someone is watching, the pending log records.
final class DNSTelemetryReporter: @unchecked Sendable {
    private let collector: DNSTelemetryCollector
    private let sink: any DNSTelemetrySink
    private let interval: TimeInterval
    private let clock: any WallClock
    private let lock = NSLock()
    private var task: Task<Void, Never>?

    init(collector: DNSTelemetryCollector, sink: any DNSTelemetrySink, interval: TimeInterval = 2, clock: any WallClock = SystemClock()) {
        self.collector = collector
        self.sink = sink
        self.interval = interval
        self.clock = clock
    }

    /// One round: metrics (whose ack switches logging on or off), then the log records that piled up. Returns the log records sent.
    @discardableResult
    func tick() async -> Int {
        if let ack = await sink.sendMetrics(collector.report()) { collector.setLoggingActive(ack.loggingActive) }
        var sent = 0
        while collector.loggingActive {
            let records = collector.takeLogRecords()
            if records.isEmpty { break }
            guard let ack = await sink.sendLogEntries(DNSLogBatch(entries: records)) else { break }  // the records are dropped, never replayed
            sent += ack.accepted
            collector.setLoggingActive(ack.loggingActive)
        }
        return sent
    }
    func start() {
        lock.lock()
        defer { lock.unlock() }
        guard task == nil else { return }
        task = Task { [self] in
            while !Task.isCancelled {
                await tick()
                try? await clock.sleep(for: interval)
            }
        }
    }
    func stop() {
        lock.lock()
        let running = task
        task = nil
        lock.unlock()
        running?.cancel()
    }
}

extension DNSResolverTransport {
    /// The resolver package's protocol, as the wire names it (the same five words).
    init(_ kind: ResolverProtocol) { self.init(rawValue: kind.rawValue) }
}
