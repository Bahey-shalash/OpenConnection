import Clocks
import Foundation
import Synchronization
import PolicyWire
import DNSResolver

/// Rolling two-minute statistics plus an on-demand buffer of log records. Thread-safe; every call is cheap. It only stores: the
/// snapshot is built by `DNSMetricsAggregator` from a copy, outside the lock (SRP-PLAT-06).
final class DNSTelemetryCollector: DNSTelemetryRecording, Sendable {
    static let windowSeconds = 120
    private static let window = TimeInterval(windowSeconds)
    static let recordLimit = 20_000
    static let pendingLimit = 512

    private struct State {
        var records: [DNSTelemetryRecord] = []
        var lifetime: [DNSResolverRole: DNSResolverLifetime] = [:]
        var running = 0
        var pending: [DNSLogRecord] = []
        var logging = false
        var configured: (primary: ResolverEndpoint?, secondary: ResolverEndpoint?) = (nil, nil)
        var droppedLogRecords = 0
    }
    private let clock: any WallClock
    private let created: Date
    private let state = Mutex(State())

    init(clock: any WallClock = SystemClock()) {
        self.clock = clock
        created = clock.now()
    }

    /// The resolvers the settings name, so cards show their endpoint before the first query.
    func setConfigured(primary: ResolverEndpoint?, secondary: ResolverEndpoint?) {
        state.withLock { state in
            state.configured = (primary, secondary)
            if state.lifetime[.primary]?.endpoint == nil { state.lifetime[.primary, default: DNSResolverLifetime()].endpoint = primary }
            if state.lifetime[.secondary]?.endpoint == nil { state.lifetime[.secondary, default: DNSResolverLifetime()].endpoint = secondary }
        }
    }
    var loggingActive: Bool { state.withLock { $0.logging } }
    func setLoggingActive(_ value: Bool) {
        state.withLock { state in
            state.logging = value
            if !value { state.pending.removeAll() }
        }
    }
    var runningCount: Int { state.withLock { $0.running } }
    /// Log records dropped because the buffer was full while nobody fetched them.
    var droppedLogRecords: Int { state.withLock { $0.droppedLogRecords } }

    func queryBegan() { state.withLock { $0.running += 1 } }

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
        state.withLock { state in
            state.running = max(0, state.running - 1)
            // A report drops what is out of the window, but nobody may ask for one for a long time.
            if let oldest = state.records.first, let newest = state.records.last,
                end.timeIntervalSince(oldest.end) > 2 * Self.window || !Self.isInWindow(newest.end, at: end)
            {
                state.records.removeAll { !Self.isInWindow($0.end, at: end) }
            }
            state.records.append(DNSTelemetryRecord(end: end, role: role, event: event))
            if state.records.count > Self.recordLimit { state.records.removeFirst(state.records.count - Self.recordLimit) }
            if role != .none { state.lifetime[role, default: DNSResolverLifetime()].record(event, end: end) }
            if state.logging {
                state.pending.append(Self.logRecord(event, role: role))
                if state.pending.count > Self.pendingLimit {
                    state.droppedLogRecords += state.pending.count - Self.pendingLimit
                    state.pending.removeFirst(state.pending.count - Self.pendingLimit)
                }
            }
        }
    }
    /// A query that ended later than now is from before the clock was set back. A second is left for two that end at once.
    private static func isInWindow(_ end: Date, at now: Date) -> Bool { (-1...window).contains(now.timeIntervalSince(end)) }
    static func isFailure(_ outcome: DNSLogOutcome) -> Bool { outcome == .timeout || outcome == .serverFailure || outcome == .noResolver }
    static func route(_ reason: DNSRouteReason?) -> DNSQueryRoute {
        switch reason {
        case .exception?: return .exception
        case .profile?: return .profile
        default: return .base
        }
    }
    /// The log entry for one query, as the service's log shows it.
    private static func logRecord(_ event: DNSQueryEvent, role: DNSResolverRole) -> DNSLogRecord {
        DNSLogRecord(
            time: event.time, appAuditToken: event.token, name: event.name, queryType: event.queryType, outcome: event.outcome, resolverRole: role,
            resolver: (event.endpoint ?? event.route?.primary).map(DNSDescribe.endpoint),
            dnsProtocol: ((event.endpoint ?? event.route?.primary)?.kind).map(DNSResolverTransport.init),
            channel: event.channel == .datagram ? .udp : .tcp, route: route(event.route?.reason), responseCode: event.responseCode,
            answerSummary: event.answerSummary, message: event.message, latencyMilliseconds: event.duration * 1_000, usedSecondary: event.usedSecondary,
            ruleID: event.ruleID, groupID: event.groupID)
    }

    /// Takes up to `limit` pending log records.
    func takeLogRecords(limit: Int = DNSLogBatch.maximumEntries) -> [DNSLogRecord] {
        state.withLock { state in
            let count = min(limit, state.pending.count)
            defer { state.pending.removeFirst(count) }
            return Array(state.pending.prefix(count))
        }
    }
    /// Queries kept for the next report.
    var keptCount: Int { state.withLock { $0.records.count } }
    var pendingCount: Int { state.withLock { $0.pending.count } }

    // MARK: Snapshot

    /// The dashboard snapshot at `now`. Records older than the window are dropped here; the aggregation runs on a copy.
    func report(now: Date? = nil) -> DNSMetricsReport {
        let now = now ?? clock.now()
        let aggregator = state.withLock { state in
            let inWindow = state.records.filter { Self.isInWindow($0.end, at: now) }
            if inWindow.count < state.records.count { state.records = inWindow }
            return DNSMetricsAggregator(
                records: inWindow, lifetime: state.lifetime, configured: state.configured, running: state.running, created: created,
                windowSeconds: Self.windowSeconds)
        }
        return aggregator.report()
    }
}

/// One query the collector keeps for the window: when it ended, the resolver card it counts for, and what happened.
struct DNSTelemetryRecord: Sendable {
    let end: Date
    let role: DNSResolverRole
    let event: DNSQueryEvent
}

/// What one resolver card remembers beyond the window: the last completion and error, the current run of equal outcomes and the
/// endpoint it was last seen at.
struct DNSResolverLifetime: Sendable {
    var lastCompletion: Date?
    var lastError: String?
    var lastErrorDate: Date?
    var lastSucceeded: Bool?
    var streak = 0
    var endpoint: ResolverEndpoint?

    /// Counts one query that ended at `end`. A cancelled query moves only the endpoint.
    mutating func record(_ event: DNSQueryEvent, end: Date) {
        let failed = DNSTelemetryCollector.isFailure(event.outcome)
        if event.outcome != .cancelled {
            lastCompletion = end
            if lastSucceeded == !failed {
                streak += 1
            } else {
                streak = 1
                lastSucceeded = !failed
            }
            if failed {
                lastError = event.message ?? event.outcome.rawValue
                lastErrorDate = end
            }
        }
        if let endpoint = event.endpoint ?? event.route?.primary { self.endpoint = endpoint }
    }
}
