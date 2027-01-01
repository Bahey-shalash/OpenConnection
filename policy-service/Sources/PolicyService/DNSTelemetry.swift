import Clocks
import Foundation
import PolicyCore
import ProcessIdentityBoundary
import PolicyWire
import Synchronization

// DNS dashboard and log backend: process resolution and the memory-only hub. The messages, and how their fields follow the
// vendor's, are in PolicyWire (`DNSTelemetryWire.swift`).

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
public final class AuditDNSProcessResolver: DNSProcessResolving, Sendable {
    private let cache = Mutex<[Data: (info: DNSProcessInfo?, at: Date)]>([:])
    private let lifetime: TimeInterval, limit: Int
    private let identity: any ProcessIdentityResolving
    private let clock: any WallClock
    public init(identity: any ProcessIdentityResolving, lifetime: TimeInterval = 30, limit: Int = 512, clock: any WallClock) {
        self.identity = identity
        self.lifetime = lifetime
        self.limit = limit
        self.clock = clock
    }
    public func resolve(_ token: Data) -> DNSProcessInfo? {
        guard token.count == AuditProcessIdentity.auditTokenByteCount else { return nil }
        let now = clock.now()
        if let hit = cache.withLock({ $0[token] }), (0..<lifetime).contains(now.timeIntervalSince(hit.at)) { return hit.info }
        let info = (try? AuditProcessIdentity.inspectToken(token)).map { subject in
            // The entry comes up to two seconds after the lookup. A program that has ended since is known by the path it had when the name was
            // asked about, and its token still says whose it was.
            let path = (try? identity.resolve(auditToken: token))?.executablePath ?? identity.lastKnownPath(auditToken: token)
            return DNSProcessInfo(path: path, userID: subject.effectiveUserID)
        }
        cache.withLock { cache in
            if cache.count >= limit { cache.removeAll() }
            cache[token] = (info, now)
        }
        return info
    }
}

// MARK: Hub

/// Memory-only holder of the latest metrics and a bounded ring of log entries. Nothing is written anywhere; a restart empties it.
public final class DNSTelemetryHub: Sendable {
    public static let defaultCapacity = 2_000
    public typealias Deliver = @Sendable (Data) -> Void
    private struct Subscriber {
        let principal: AgentPrincipal
        let interest: DNSSubscription
        let othersAllowed: Bool
        let systemAccounts: Bool
        let deliver: Deliver
    }

    /// Everything that changes, behind one lock.
    private struct State {
        var ring: [DNSLogEntry] = []
        var nextSequence: UInt64 = 1
        var report: DNSMetricsReport?
        var reportAt: Date?
        var subscribers: [UUID: Subscriber] = [:]
        var lastLogRequest: Date?
        var lastMetricsRequest: Date?
        /// How often somebody began to look at the statistics or the log. The proxy reports at once each time.
        var watchCount: UInt64 = 0
        /// The proxy hears of changes (`follow`), so it need not report while nobody looks.
        var callsProxy = false
        var pushCount: UInt64 = 0
        var othersHidden: @Sendable () async -> Bool = { true }
        /// Entries dropped because a record was invalid (too long, bad name) (BUG-SVC-05).
        var rejectedRecordCount = 0
        var lastLogSequence: UInt64 { nextSequence - 1 }

        func loggingActive(_ now: Date, keepAlive: TimeInterval) -> Bool {
            if subscribers.values.contains(where: { $0.interest.log }) { return true }
            return Self.isRecent(lastLogRequest, now, within: keepAlive)
        }
        /// Whether anybody would see new statistics.
        func isWatched(_ now: Date, keepAlive: TimeInterval) -> Bool {
            subscribers.values.contains { $0.interest.metrics } || Self.isRecent(lastMetricsRequest, now, within: DNSTelemetryHub.metricsKeepAlive)
                || loggingActive(now, keepAlive: keepAlive)
        }
        /// A clock that was set back does not make a request last longer.
        private static func isRecent(_ request: Date?, _ now: Date, within limit: TimeInterval) -> Bool {
            request.map { abs(now.timeIntervalSince($0)) < limit } ?? false
        }
    }
    private let state = Mutex(State())
    private let clock: any WallClock
    public let capacity: Int
    /// A report older than this is flagged stale.
    public let staleAfter: TimeInterval
    /// Logging stays on this long after the last `dnsLog` request, so a one-shot query can see the next entries.
    public let loggingKeepAlive: TimeInterval
    /// The proxy goes on reporting this long after somebody asked for the statistics once.
    static let metricsKeepAlive: TimeInterval = 30
    /// A request for the statistics is answered from a report no older than this, else from the one it calls for.
    static let freshFor: TimeInterval = 5
    /// How long such a request waits for the proxy.
    static let freshWait: TimeInterval = 1
    /// Raised when the proxy's open call (`ProviderRPC.nextDNSState`) may have news.
    let proxyNews = ChangeSignal()
    /// Raised with every report of the proxy.
    private let reports = ChangeSignal()
    public var rejectedRecords: Int { state.withLock { $0.rejectedRecordCount } }

    /// `clock` defaults to the live one for the client packages' tests; the daemon passes its own.
    public init(
        capacity: Int = DNSTelemetryHub.defaultCapacity, staleAfter: TimeInterval = 30, loggingKeepAlive: TimeInterval = 120,
        clock: any WallClock = SystemClock()
    ) {
        precondition(capacity > 0)
        self.capacity = capacity
        self.staleAfter = staleAfter
        self.loggingKeepAlive = loggingKeepAlive
        self.clock = clock
    }

    /// Whether "Hide my connections from other users" is on. Default: hidden (the safe answer) until the host sets it.
    public func setOthersHiddenProvider(_ provider: @escaping @Sendable () async -> Bool) { state.withLock { $0.othersHidden = provider } }

    public var subscriberCount: Int { state.withLock { $0.subscribers.count } }
    public var lastLogSequence: UInt64 { state.withLock { $0.lastLogSequence } }
    public var entryCount: Int { state.withLock { $0.ring.count } }

    /// On while a client is subscribed to the log or asked for it recently.
    public var loggingActive: Bool {
        let now = clock.now()
        return state.withLock { $0.loggingActive(now, keepAlive: loggingKeepAlive) }
    }

    /// Lets the proxy hear at once of whatever `changes` announces. Without this it has to ask, and reports every two seconds.
    public func follow(_ changes: ServiceChangeHub) {
        state.withLock { $0.callsProxy = true }
        changes.observe { [proxyNews] kinds in
            if !kinds.isDisjoint(with: [.configuration, .settings, .activeProfile]) { proxyNews.raise() }
        }
    }
    /// Whether a proxy waits for news.
    public var isFollowed: Bool { proxyNews.isFollowed }
    /// How often somebody began to look, for the state the proxy follows. nil without `follow`: then the proxy must not wait for news.
    var watchCount: UInt64? { state.withLock { $0.callsProxy ? $0.watchCount : nil } }

    /// Runs `edit`, by which somebody looks, and calls the proxy if nobody did before.
    private func look(_ edit: (inout State) -> Void) {
        let now = clock.now()
        let began = state.withLock { state in
            let before = state.isWatched(now, keepAlive: loggingKeepAlive)
            edit(&state)
            guard !before, state.isWatched(now, keepAlive: loggingKeepAlive) else { return false }
            state.watchCount += 1
            return true
        }
        if began { proxyNews.raise() }
    }

    // MARK: Ingest

    public func ingestMetrics(_ value: DNSMetricsReport) async -> DNSTelemetryAck {
        let now = clock.now()
        let targets = state.withLock { state -> (active: Bool, watched: Bool?, subscribers: [Subscriber]) in
            state.report = value
            state.reportAt = now
            return (
                state.loggingActive(now, keepAlive: loggingKeepAlive), state.callsProxy ? state.isWatched(now, keepAlive: loggingKeepAlive) : nil,
                state.subscribers.values.filter { $0.interest.metrics }
            )
        }
        reports.raise()
        if !targets.subscribers.isEmpty {
            let snapshot = metricsSnapshot()
            for subscriber in targets.subscribers {
                deliver(
                    DNSPush(
                        sequence: nextPushSequence(), metrics: snapshot, entries: [], previousLogSequence: lastLogSequence, lastLogSequence: lastLogSequence),
                    to: subscriber)
            }
        }
        return DNSTelemetryAck(loggingActive: targets.active, accepted: 0, isWatched: targets.watched)
    }

    /// Adds entries (already resolved by `makeEntries`) and pushes them to the subscribers allowed to see them.
    @discardableResult
    public func ingest(_ resolved: [(record: DNSLogRecord, process: DNSProcessInfo?)]) async -> DNSTelemetryAck {
        let hiddenProvider = state.withLock { $0.othersHidden }
        let hidden = await hiddenProvider()
        let now = clock.now()
        let (added, previous, last, targets, active) = state.withLock { state -> ([DNSLogEntry], UInt64, UInt64, [Subscriber], Bool) in
            let previous = state.lastLogSequence
            var added: [DNSLogEntry] = []
            for (record, process) in resolved {
                guard var entry = Self.makeEntry(record, process: process, now: now) else {
                    state.rejectedRecordCount += 1
                    continue
                }
                entry.sequence = state.nextSequence
                state.nextSequence += 1
                state.ring.append(entry)
                added.append(entry)
            }
            if state.ring.count > capacity { state.ring.removeFirst(state.ring.count - capacity) }
            return (
                added, previous, state.lastLogSequence, state.subscribers.values.filter { $0.interest.log },
                state.loggingActive(now, keepAlive: loggingKeepAlive)
            )
        }
        for subscriber in targets {
            let visible = added.filter {
                Self.visible($0, to: subscriber.principal.userID, includeOthers: subscriber.othersAllowed && !hidden, systemAccounts: subscriber.systemAccounts)
            }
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
    /// The entry for one record, without its sequence number (the caller numbers it under the lock), or nil when the record is invalid.
    private static func makeEntry(_ record: DNSLogRecord, process: DNSProcessInfo?, now: Date) -> DNSLogEntry? {
        guard !record.name.isEmpty, record.name.utf8.count <= 1_024, record.queryType.utf8.count <= 16, record.channel.rawValue.utf8.count <= 8,
            record.route.rawValue.utf8.count <= 16
        else { return nil }
        // The provider is trusted for facts about DNS, not for time: an entry cannot be dated in the future or long ago.
        let time = min(now, max(record.time, now.addingTimeInterval(-3_600)))
        return DNSLogEntry(
            sequence: 0, time: time, name: Self.clip(record.name, 1_024) ?? "", queryType: Self.clip(record.queryType, 16) ?? "?",
            outcome: record.outcome,
            resolverRole: record.resolverRole, resolver: Self.clip(record.resolver, 300),
            dnsProtocol: Self.clip(record.dnsProtocol?.rawValue, 8).map(DNSResolverTransport.init(rawValue:)),
            channel: Self.clip(record.channel.rawValue, 8).map(DNSQueryChannel.init(rawValue:)) ?? .udp,
            route: Self.clip(record.route.rawValue, 16).map(DNSQueryRoute.init(rawValue:)) ?? .base,
            responseCode: record.responseCode.map { max(0, min($0, 4095)) },
            answerSummary: Self.clip(record.answerSummary, 400),
            message: Self.clip(record.message, 300),
            latencyMilliseconds: record.latencyMilliseconds.flatMap { $0.isFinite && $0 >= 0 ? min($0, 600_000) : nil },
            usedSecondary: record.usedSecondary, process: Self.clip(process?.path, 1_024), userID: process?.userID,
            ruleID: record.outcome == .blocked ? Self.clip(record.ruleID, 200) : nil, groupID: record.outcome == .blocked ? Self.clip(record.groupID, 200) : nil
        )
    }

    // MARK: Queries

    /// The statistics for somebody who asks now. A proxy nobody watched has sent none for a while, so it is called and given a moment.
    public func freshMetrics() async -> DNSMetricsSnapshot {
        let seen = reports.count
        look { $0.lastMetricsRequest = clock.now() }
        let age = state.withLock { $0.reportAt }.map { abs(clock.now().timeIntervalSince($0)) } ?? .infinity
        if age >= Self.freshFor, isFollowed { await waitForReport(past: seen) }
        return metricsSnapshot()
    }
    private func waitForReport(past seen: UInt64) async {
        let caller = UUID()
        let deadline = clock.uptime() + Self.freshWait
        let limit = Task { [clock, reports] in
            try? await clock.sleep(untilUptime: deadline)
            reports.end(caller)
        }
        // The end can come before the wait begins, so the wait looks at the time itself.
        _ = await reports.wait(past: seen, for: caller) { [clock] in clock.uptime() < deadline }
        limit.cancel()
    }

    public func metricsSnapshot() -> DNSMetricsSnapshot {
        let now = clock.now()
        return state.withLock { state in
            DNSMetricsSnapshot(
                report: state.report, receivedAt: state.reportAt, stale: state.reportAt.map { abs(now.timeIntervalSince($0)) > staleAfter } ?? true,
                loggingActive: state.loggingActive(now, keepAlive: loggingKeepAlive))
        }
    }

    static func visible(_ entry: DNSLogEntry, to viewer: UInt32, includeOthers: Bool, systemAccounts: Bool) -> Bool {
        if includeOthers || systemAccounts && entry.userID.map(SystemAccounts.contains) == true { return true }
        // An entry whose process could not be resolved belongs to nobody the viewer can prove, so only the "others" view shows it.
        return entry.userID == viewer
    }

    /// - Parameter includeOthers, systemAccounts: the caller has already decided that the viewer may see the entries of other users, or of
    ///   programs under a system account.
    /// - Parameter limit: 1...1000. Without `afterSequence` the newest `limit` matches; with it the oldest `limit` after the cursor.
    public func query(_ filter: DNSLogFilter, limit: Int, viewer: UInt32, includeOthers: Bool, systemAccounts: Bool = false, noteRequest: Bool = true) throws
        -> DNSLogResult
    {
        guard (1...1_000).contains(limit) else { throw ServiceReplyError.invalid("Limit must be 1...1000") }
        let now = clock.now()
        let name = filter.nameContains?.lowercased()
        let process = filter.processContains?.lowercased()
        let resolver = filter.resolverContains?.lowercased()
        if noteRequest { look { $0.lastLogRequest = now } }
        return state.withLock { state in
            let cursor = filter.afterSequence ?? 0
            let oldest = state.ring.first?.sequence ?? state.nextSequence
            var matches: [DNSLogEntry] = []
            let wantsOldestFirst = filter.afterSequence != nil
            // Walked in place: a copy of the whole ring (up to the capacity of entries) per request is not needed to read it backwards.
            let source = wantsOldestFirst ? AnySequence(state.ring) : AnySequence(state.ring.reversed())
            for entry in source {
                if entry.sequence <= cursor { if wantsOldestFirst { continue } else { break } }
                guard Self.visible(entry, to: viewer, includeOthers: includeOthers, systemAccounts: systemAccounts) else { continue }
                if let since = filter.since, entry.time < since { continue }
                if let until = filter.until, entry.time > until { continue }
                if let name, !entry.name.lowercased().contains(name) { continue }
                if let process, !(entry.process?.lowercased().contains(process) ?? false) { continue }
                if let resolver,
                    !([entry.resolver, entry.dnsProtocol?.rawValue, entry.resolverRole.rawValue].compactMap { $0 }.contains {
                        $0.lowercased().contains(resolver)
                    })
                {
                    continue
                }
                if let outcome = filter.outcome, entry.outcome != outcome { continue }
                if filter.errorsOnly == true, !entry.outcome.isError { continue }
                matches.append(entry)
                if matches.count == limit { break }
            }
            if !wantsOldestFirst { matches.reverse() }
            let missed: UInt64 = oldest > cursor ? oldest - cursor - 1 : 0
            return DNSLogResult(
                entries: matches, lastSequence: state.lastLogSequence, missed: filter.afterSequence == nil ? 0 : missed,
                loggingActive: state.loggingActive(now, keepAlive: loggingKeepAlive), capacity: capacity)
        }
    }

    /// Empties the ring when the history is erased; a restart does the same. Sequence numbers go on, so a client that follows the log keeps
    /// its place.
    public func clear() { state.withLock { $0.ring.removeAll() } }

    // MARK: Push

    @discardableResult
    public func subscribe(principal: AgentPrincipal, interest: DNSSubscription, othersAllowed: Bool, systemAccounts: Bool = false, deliver: @escaping Deliver)
        -> UUID
    {
        let id = UUID()
        look {
            $0.subscribers[id] = Subscriber(
                principal: principal, interest: interest, othersAllowed: othersAllowed, systemAccounts: systemAccounts, deliver: deliver)
        }
        return id
    }
    public func unsubscribe(_ id: UUID) { state.withLock { _ = $0.subscribers.removeValue(forKey: id) } }

    private func nextPushSequence() -> UInt64 {
        state.withLock { state in
            state.pushCount += 1
            return state.pushCount
        }
    }
    private func deliver(_ push: DNSPush, to subscriber: Subscriber) {
        if let data = try? WireCoding.encoder.encode(push) { subscriber.deliver(data) }
    }
}
