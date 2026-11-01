import Clocks
import Foundation
import Observation
import PolicyWire
import AgentClient

/// The DNS proxy's live numbers and log, from the policy service.
public protocol DNSSource: Sendable {
    func metrics() async throws -> DNSMetricsSnapshot
    func log(filter: DNSLogFilter, limit: Int) async throws -> DNSLogResult
    func subscribe(_ subscription: DNSSubscription) async throws -> DNSSubscriptionReply
    func unsubscribe() async throws
    func setUpdateHandler(_ handler: (@Sendable (DNSPush) -> Void)?)
}
extension AgentClient: DNSSource {
    public func metrics() async throws -> DNSMetricsSnapshot { try await dnsMetrics() }
    public func log(filter: DNSLogFilter, limit: Int) async throws -> DNSLogResult { try await dnsLog(filter: filter, limit: limit) }
    public func subscribe(_ subscription: DNSSubscription) async throws -> DNSSubscriptionReply { try await subscribeToDNS(subscription) }
    public func unsubscribe() async throws { _ = try await unsubscribeFromDNS() }
    public func setUpdateHandler(_ handler: (@Sendable (DNSPush) -> Void)?) { onDNSUpdate = handler }
}

/// One point of the response-time chart, taken from each metrics report as it arrives.
public struct DNSSample: Identifiable, Equatable, Sendable {
    public var date: Date
    public var averageMilliseconds: Double?
    public var queries: Int
    public var failures: Int
    public var id: Date { date }
}

/// A card of the dashboard: summary, primary, secondary or exception resolver.
public struct DNSResolverCard: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable {
        case primary, secondary, exception
        var title: String {
            switch self {
            case .primary: tr("Primary Resolver")
            case .secondary: tr("Secondary Resolver")
            case .exception: tr("Exception Resolver")
            }
        }
    }
    public var kind: Kind
    public var title: String { kind.title }
    public var endpoint: String?
    public var dnsProtocol: String?
    public var completed: Int
    public var succeeded: Int
    public var failed: Int
    /// Queries that went to this resolver because the primary failed or was too slow.
    public var failovers: Int
    public var averageMilliseconds: Double?
    public var maximumMilliseconds: Double?
    public var running: Int
    public var aborted: Int
    public var lastError: String?
    public var successRate: Double? { completed > 0 ? Double(succeeded) / Double(completed) : nil }
    public var id: String { kind.rawValue }
}

@MainActor @Observable public final class DNSDashboardModel {
    /// A window that opened before the service connected subscribes as soon as the source arrives.
    public var source: (any DNSSource)? { didSet { if source == nil { subscribed = false } else if users > 0, !subscribed { Task { await start() } } } }
    /// Whether other users' entries are asked for. The service honours it only for an administrator while hiding is off.
    public var includeOtherUsers: () -> Bool = { false }
    public private(set) var snapshot: DNSMetricsSnapshot?
    public private(set) var samples: [DNSSample] = []
    public private(set) var entries: [DNSLogEntry] = []
    public private(set) var loggingActive = false
    public private(set) var capacity = 0
    public private(set) var missed: UInt64 = 0
    public private(set) var status = tr("Connect the policy service to see DNS activity.")
    public private(set) var subscribed = false
    public private(set) var lastSequence: UInt64 = 0
    /// Entries at or below this sequence were cleared by the user and stay hidden.
    private var clearedThrough: UInt64 = 0
    private var users = 0
    private var gate = false
    public var clock: any WallClock
    public static let entryLimit = 2000
    public static let sampleLimit = 120

    // Log view state
    public var paused = false
    public var filterText = ""
    public var errorsOnly = false
    /// Only queries the DNS proxy answered itself because a blocklist or deny rule covers the name.
    public var blockedOnly = false

    public init(clock: any WallClock = SystemClock()) { self.clock = clock }

    // MARK: lifetime

    /// A window that shows DNS data calls this when it appears and `release` when it goes. The subscription lives while any is open.
    public func acquire() async {
        users += 1
        if users == 1 { await start() }
    }
    public func release() async {
        users = max(0, users - 1)
        if users == 0 { await stop() }
    }
    func start() async {
        guard let source, !subscribed, !gate else { return }
        gate = true
        defer { gate = false }
        source.setUpdateHandler { [weak self] push in Task { @MainActor in self?.handle(push) } }
        do {
            let other = includeOtherUsers() ? true : nil
            let reply = try await source.subscribe(DNSSubscription(metrics: true, log: true, includeOtherUsers: other))
            subscribed = true
            apply(reply.metrics)
            capacity = reply.capacity
            var filter = DNSLogFilter()
            filter.includeOtherUsers = other
            let initial = try await source.log(filter: filter, limit: 500)
            merge(initial.entries, replacing: true)
            lastSequence = max(lastSequence, initial.lastSequence)
            loggingActive = initial.loggingActive
            capacity = initial.capacity
            status = tr("Live. The service keeps DNS activity in memory only.")
        } catch {
            status = tr("DNS activity could not be read:") + " " + ServiceText.describe(error: error)
        }
    }
    func stop() async {
        guard let source else { return }
        source.setUpdateHandler(nil)
        if subscribed { try? await source.unsubscribe() }
        subscribed = false
    }

    // MARK: data

    func apply(_ s: DNSMetricsSnapshot) {
        snapshot = s
        loggingActive = s.loggingActive
        guard let report = s.report else { return }
        let when = s.receivedAt ?? clock.now()
        if samples.last?.date != when {
            samples.append(
                DNSSample(
                    date: when, averageMilliseconds: report.summaryMetrics.averageResponseTime.map { $0 * 1000 }, queries: report.summaryMetrics.queryCount,
                    failures: report.summaryMetrics.failureCount))
            if samples.count > Self.sampleLimit { samples.removeFirst(samples.count - Self.sampleLimit) }
        }
    }

    /// A pushed update. A gap in the log sequence means a push was lost, so the log catches up from the service.
    public func handle(_ push: DNSPush) {
        if let m = push.metrics { apply(m) }
        guard !paused else { return }
        if push.previousLogSequence != lastSequence, lastSequence != 0, push.previousLogSequence > lastSequence {
            Task { await catchUp() }
            return
        }
        merge(push.entries, replacing: false)
        lastSequence = max(lastSequence, push.lastLogSequence)
    }
    /// Reads what happened since the last entry seen, in pages.
    public func catchUp() async {
        guard let source, !gate else { return }
        gate = true
        defer { gate = false }
        do {
            while true {
                var filter = DNSLogFilter()
                filter.afterSequence = lastSequence
                filter.includeOtherUsers = includeOtherUsers() ? true : nil
                let page = try await source.log(filter: filter, limit: 1000)
                merge(page.entries, replacing: false)
                missed += page.missed
                lastSequence = max(lastSequence, page.lastSequence)
                loggingActive = page.loggingActive
                capacity = page.capacity
                if page.entries.count < 1000 { break }
            }
        } catch { status = tr("DNS activity could not be read:") + " " + ServiceText.describe(error: error) }
    }
    private func merge(_ new: [DNSLogEntry], replacing: Bool) {
        var all = replacing ? [] : entries
        let known = Set(all.map(\.sequence))
        all.append(contentsOf: new.filter { !known.contains($0.sequence) && $0.sequence > clearedThrough })
        all.sort { $0.sequence < $1.sequence }
        if all.count > Self.entryLimit { all.removeFirst(all.count - Self.entryLimit) }
        entries = all
        if let last = all.last { lastSequence = max(lastSequence, last.sequence) }
    }

    /// Pause stops the list from changing. Resume reads what was missed.
    public func setPaused(_ value: Bool) async {
        paused = value
        if !value { await catchUp() }
    }
    /// Empties the list. Entries seen so far stay hidden; new ones appear.
    public func clear() {
        clearedThrough = lastSequence
        entries = []
    }
    public func refreshMetrics() async {
        guard let source else { return }
        do { apply(try await source.metrics()) } catch { status = tr("DNS activity could not be read:") + " " + ServiceText.describe(error: error) }
    }

    // MARK: views of the data

    public var visibleEntries: [DNSLogEntry] {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return entries.filter { e in
            if errorsOnly && !e.outcome.isError { return false }
            if blockedOnly && e.outcome != .blocked { return false }
            if q.isEmpty { return true }
            return [e.name, e.process ?? "", e.resolver ?? "", e.dnsProtocol?.rawValue ?? "", e.message ?? "", e.answerSummary ?? "", e.outcome.rawValue]
                .contains {
                    $0.lowercased().contains(q)
                }
        }
    }
    public var summary: DNSSummaryMetrics? { snapshot?.report?.summaryMetrics }
    /// Names blocked in the log read so far, most often first, with the rule that blocked them (as Pi-hole's top list).
    public var topBlocked: [(name: String, count: Int, ruleID: String?)] {
        var counts: [String: (Int, String?)] = [:]
        for e in entries where e.outcome == .blocked {
            let k = e.name.lowercased()
            counts[k] = ((counts[k]?.0 ?? 0) + 1, e.ruleID ?? counts[k]?.1)
        }
        return counts.map { (name: $0.key, count: $0.value.0, ruleID: $0.value.1) }.sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }
    }
    public var stale: Bool { snapshot?.stale ?? false }
    public var cards: [DNSResolverCard] {
        guard let r = snapshot?.report else { return [] }
        func card(_ kind: DNSResolverCard.Kind, _ m: DNSResolverMetrics?) -> DNSResolverCard? {
            guard let m else { return nil }
            return DNSResolverCard(
                kind: kind, endpoint: m.serverName ?? m.endpoint, dnsProtocol: m.dnsProtocol?.rawValue, completed: m.completionCount, succeeded: m.successCount,
                failed: m.failureCount, failovers: m.secondaryUsageCount,
                averageMilliseconds: m.averageResponseTime.map { $0 * 1000 }, maximumMilliseconds: m.maximumResponseTime.map { $0 * 1000 },
                running: m.runningCount, aborted: m.abortionCount, lastError: m.lastError)
        }
        return [card(.primary, r.primaryResolverMetrics), card(.secondary, r.secondaryResolverMetrics), card(.exception, r.exceptionResolverMetrics)].compactMap
        { $0 }
    }
    /// Queries per protocol, largest first.
    public var queriesByProtocol: [(name: String, count: Int)] {
        (summary?.queriesByProtocol ?? [:]).map { (name: $0.key, count: $0.value) }.sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }
    }
    /// Queries by the route they took: an exception, the profile's own resolver, or the base setting.
    public var routes: [(name: String, count: Int)] {
        guard let s = summary else { return [] }
        return [(tr("Exceptions"), s.exceptionRouteCount), (tr("Profile resolver"), s.profileRouteCount), (tr("Default resolver"), s.baseRouteCount)].filter {
            $0.1 > 0
        }.map { (name: $0.0, count: $0.1) }
    }
    public var failovers: Int { cards.reduce(0) { $0 + $1.failovers } }
}
