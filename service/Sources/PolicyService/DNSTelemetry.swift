import Clocks
import Foundation
import ProcessIdentityBoundary
import PolicyWire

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
public final class AuditDNSProcessResolver: DNSProcessResolving, @unchecked Sendable {
    private let lock = NSLock()
    private var cache: [Data: (info: DNSProcessInfo?, at: Date)] = [:]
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
        if let hit = lock.withLock({ cache[token] }), now.timeIntervalSince(hit.at) < lifetime { return hit.info }
        let identity = try? identity.resolve(auditToken: token)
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
    private let clock: any WallClock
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
    public func setOthersHiddenProvider(_ provider: @escaping @Sendable () async -> Bool) { lock.withLock { othersHidden = provider } }

    public var subscriberCount: Int { lock.withLock { subscribers.count } }
    public var lastLogSequence: UInt64 { lock.withLock { nextSequence - 1 } }
    public var entryCount: Int { lock.withLock { ring.count } }

    /// On while a client is subscribed to the log or asked for it recently.
    public var loggingActive: Bool { lock.withLock { loggingActiveLocked(clock.now()) } }
    private func loggingActiveLocked(_ now: Date) -> Bool {
        if subscribers.values.contains(where: { $0.interest.log }) { return true }
        guard let last = lastLogRequest else { return false }
        return now.timeIntervalSince(last) < loggingKeepAlive
    }

    // MARK: Ingest

    public func ingestMetrics(_ value: DNSMetricsReport) async -> DNSTelemetryAck {
        let now = clock.now()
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
        let now = clock.now()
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
        guard !record.name.isEmpty, record.name.utf8.count <= 1_024, record.queryType.utf8.count <= 16, record.channel.rawValue.utf8.count <= 8,
            record.route.rawValue.utf8.count <= 16
        else { return nil }
        // The provider is trusted for facts about DNS, not for time: an entry cannot be dated in the future or long ago.
        let time = min(now, max(record.time, now.addingTimeInterval(-3_600)))
        var entry = DNSLogEntry(
            sequence: nextSequence, time: time, name: Self.clip(record.name, 253) ?? "", queryType: Self.clip(record.queryType, 16) ?? "?",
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
        entry.sequence = nextSequence
        nextSequence += 1
        return entry
    }

    // MARK: Queries

    public func metricsSnapshot() -> DNSMetricsSnapshot {
        let now = clock.now()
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
        let now = clock.now()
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
        if let data = try? WireCoding.encoder.encode(push) { subscriber.deliver(data) }
    }
}
