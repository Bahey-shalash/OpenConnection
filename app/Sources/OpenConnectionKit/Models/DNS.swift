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
            case .primary: tr("DNS Server")
            case .secondary: tr("Backup DNS Server")
            case .exception: tr("Server for Exceptions")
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
    /// The same in whole percent. 100 and 0 mean all and none: rounding must not say either of a server that is close to it.
    var successPercent: Int? {
        successRate.map { rate in
            let percent = Int((rate * 100).rounded())
            return succeeded == completed || succeeded == 0 ? percent : min(max(percent, 1), 99)
        }
    }
    public var id: String { kind.rawValue }
}

/// One row of the DNS log, with the values it sorts by.
public struct DNSLogRow: Identifiable, Sendable {
    public let entry: DNSLogEntry
    public var id: UInt64 { entry.sequence }
    public var time: Date { entry.time }
    public var name: String { entry.name }
    public var app: String { entry.process.map(AppName.of) ?? "–" }
    public var answer: String { entry.outcome.title }
    public var server: String { entry.resolver ?? "–" }
}

extension DNSLogOutcome {
    /// How a lookup ended, in words.
    var title: String {
        switch self {
        case .answered, .truncated: tr("Answered")
        case .timeout: tr("No answer in time")
        case .serverFailure, .notImplemented: tr("Server error")
        case .noResolver: tr("No DNS server")
        case .formatError: tr("Not understood")
        case .refused: tr("Refused")
        case .dropped, .cancelled: tr("Given up")
        case .blocked: tr("Blocked")
        }
    }
}

extension DNSLogEntry {
    /// What came back, or why nothing did.
    var details: String {
        if let message, let reason = Self.reason(message) { return reason }
        if let answerSummary, !answerSummary.isEmpty { return answerSummary }
        switch (outcome, responseCode) {
        case (.answered, 0): return tr("No entry of this kind")
        case (.answered, 3): return tr("This name does not exist")
        default: return message ?? ""
        }
    }
    /// A reason of the proxy as a person reads it.
    static func words(for phrase: String) -> String { reason(phrase) ?? phrase }
    /// The proxy gives its reasons as fixed technical phrases. A phrase without words here is shown as it came.
    private static func reason(_ phrase: String) -> String? {
        switch phrase {
        case "resolver timed out": tr("The server did not answer in time")
        case "resolver unreachable": tr("The server could not be reached")
        case "resolver authentication failed": tr("The server could not prove who it is")
        case "invalid answer from the resolver": tr("The server's answer was not valid")
        case "redirect refused": tr("The server pointed to another address, which is not followed")
        case "resolver configuration invalid": tr("The server is not set up correctly")
        case "all resolvers failed": tr("No server answered")
        case "no system resolver available": tr("macOS has no DNS server at the moment")
        case "answered by the DNS proxy, so that lookups stay with it": tr("Answered by OpenConnection, so that lookups stay with it")
        case "answered by the DNS proxy: onion names belong to Tor, not to DNS": tr("Answered by OpenConnection: onion names belong to Tor, not to DNS")
        default: nil
        }
    }
}

@MainActor @Observable public final class DNSDashboardModel {
    /// A window that opened before the service connected subscribes as soon as the source arrives.
    public var source: (any DNSSource)? {
        didSet {
            connections += 1
            if source == nil {
                subscribed = false
                status = Self.noService
            } else {
                Task { await followPages() }
            }
        }
    }
    /// How often the service came or went.
    private var connections = 0
    /// Whether other users' entries are asked for. The service honours it only for an administrator while hiding is off.
    public var includeOtherUsers: () -> Bool = { false }
    public private(set) var snapshot: DNSMetricsSnapshot?
    public private(set) var samples: [DNSSample] = []
    public private(set) var entries: [DNSLogEntry] = []
    public private(set) var loggingActive = false
    public private(set) var capacity = 0
    public private(set) var missed: UInt64 = 0
    public private(set) var status = noService
    static var live: String { tr("Live. Lookups are listed only while you look, and kept only in memory.") }
    private static var noService: String { tr("Connect the background service to see DNS activity.") }
    /// The first answer is on its way. The page says nothing yet, so that opening it does not begin with a false alarm.
    public private(set) var reading = false
    public private(set) var subscribed = false
    public private(set) var lastSequence: UInt64 = 0
    /// Entries at or below this sequence were cleared by the user and stay hidden.
    /// What Clear took away: the numbers up to here, of lookups no later than this. A restarted service counts from the start again.
    private var clearedThrough: UInt64 = 0
    private var clearedAt = Date.distantPast
    private var users = 0
    private var gate = false
    /// Opens or closes the subscription at this moment.
    private var change: Task<Void, Never>?
    public var clock: any WallClock
    let keptRows = Kept<Bool, [DNSLogRow]>()
    public static let entryLimit = 2000
    public static let sampleLimit = 120

    // Log view state
    public var paused = false
    public var filterText = ""
    public var errorsOnly = false
    /// Only queries the DNS proxy answered itself because a blocklist or deny rule covers the name.
    public var blockedOnly = false
    /// What was picked and unfolded on the DNS page, kept while another page shows.
    public var tab = 0
    public var showsDetails = false
    public var selection = Set<UInt64>()
    public var sortOrder = [KeyPathComparator(\DNSLogRow.time, order: .reverse)]
    /// While the person is on the list, nothing after this entry is shown, so that no row moves under the pointer.
    public private(set) var heldThrough: UInt64?
    private var heldTop: [String]?

    public init(clock: any WallClock = SystemClock()) { self.clock = clock }

    // MARK: lifetime

    /// A window that shows DNS data calls this when it appears and `release` when it goes. The subscription lives while any is open.
    public func acquire() async {
        users += 1
        await followPages()
    }
    public func release() async {
        users = max(0, users - 1)
        await followPages()
    }
    /// Returns once the subscription is as the open pages want it. One change at a time: a page often comes while the service still hears that
    /// the one before is gone. In a task of its own, because leaving a page cancels the page's, and the next one would find no subscription.
    private func followPages() async {
        let running =
            change
            ?? Task {
                await openOrClose()
                change = nil
            }
        change = running
        await running.value
    }
    private func openOrClose() async {
        while source != nil, (users > 0) != subscribed {
            guard users > 0 else {
                await stop()
                continue
            }
            let asked = connections
            await start()
            // The service refused. The page says so, and the next page or the next connection tries again.
            if !subscribed, asked == connections { return }
        }
    }
    private func start() async {
        guard let source else { return }
        gate = true
        reading = snapshot == nil
        defer { (gate, reading) = (false, false) }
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
            // A number lower than the one held is a restarted service's log: what was remembered by number belongs to the log before.
            if initial.lastSequence < lastSequence { (heldThrough, selection, missed) = (nil, [], 0) }
            lastSequence = initial.lastSequence
            merge(initial.entries, replacing: true)
            loggingActive = initial.loggingActive
            capacity = initial.capacity
            status = Self.live
        } catch {
            status = tr("DNS activity could not be read: %@", errorText(error))
        }
    }
    private func stop() async {
        guard let source else { return }
        source.setUpdateHandler(nil)
        try? await source.unsubscribe()
        subscribed = false
    }

    /// No window is open: lets go of the log and the chart. The service keeps the log, and the next page reads it again.
    func rest() {
        guard users == 0 else { return }
        entries = []
        samples = []
        snapshot = nil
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
        } catch { status = tr("DNS activity could not be read: %@", errorText(error)) }
    }
    private func merge(_ new: [DNSLogEntry], replacing: Bool) {
        var all = replacing ? [] : entries
        let known = Set(all.map(\.sequence))
        all.append(contentsOf: new.filter { !known.contains($0.sequence) && ($0.sequence > clearedThrough || $0.time > clearedAt) })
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
        missed = 0
        clearedThrough = lastSequence
        clearedAt = entries.map(\.time).max() ?? clearedAt
        entries = []
        selection = []
        heldThrough = nil
    }

    /// Whether a search or a button above the list hides some of it.
    public var filtersActive: Bool { blockedOnly || errorsOnly || !filterText.trimmingCharacters(in: .whitespaces).isEmpty }
    public func resetFilters() { (blockedOnly, errorsOnly, filterText) = (false, false, "") }

    // MARK: a list that holds still

    /// Stops the log from moving while the person is on it, or lets it follow the newest again.
    public func hold(_ on: Bool) {
        if !on { heldThrough = nil } else if heldThrough == nil { heldThrough = lastSequence }
    }
    /// Whether a picked row is in the list. A pick that a search or a filter hides holds nothing.
    public var hasListedSelection: Bool {
        !selection.isEmpty && visibleEntries.contains { selection.contains($0.sequence) && $0.sequence <= (heldThrough ?? .max) }
    }
    /// How many entries wait while the list holds still.
    public var waiting: Int {
        guard let heldThrough else { return 0 }
        return visibleEntries.count { $0.sequence > heldThrough }
    }
    /// Shows the waiting entries.
    public func showNew() {
        selection = []
        if heldThrough != nil { heldThrough = lastSequence }
    }
    /// The log's rows as they show: filtered, held and sorted.
    public var logRows: [DNSLogRow] {
        // Kept: the page and Copy ask again at every redraw.
        keptRows.value {
            let shown = heldThrough.map { last in visibleEntries.filter { $0.sequence <= last } } ?? visibleEntries
            return shown.map(DNSLogRow.init).sorted(using: sortOrder)
        }
    }
    /// The same for the dashboard's most blocked names: they keep their places while the pointer is on them.
    public func holdTop(_ on: Bool) {
        let names = on ? shownTopBlocked.map(\.name) : []
        heldTop = names.isEmpty ? nil : names
    }
    public var shownTopBlocked: [(name: String, count: Int, ruleID: String?)] {
        let top = topBlocked
        let held = (heldTop ?? []).compactMap { name in top.first { $0.name == name } }
        return held.isEmpty ? Array(top.prefix(10)) : held
    }
    /// What Command-C puts on the clipboard. Nothing while a filter hides what was picked, so that the clipboard stays as it is.
    public var copied: String? {
        let lines = selection.isEmpty ? "" : copyLines(selection)
        return lines.isEmpty ? nil : lines
    }
    /// The picked rows as lines of text, for Copy.
    public func copyLines(_ ids: Set<UInt64>) -> String {
        logRows.filter { ids.contains($0.id) }.map(\.entry).map {
            "\($0.time.formatted(.iso8601))\t\($0.name) \($0.queryType)\t\($0.resolver ?? "")\t\($0.dnsProtocol?.rawValue ?? "")"
                + "\t\($0.outcome.rawValue)\t\($0.details)"
        }.joined(separator: "\n")
    }
    public func refreshMetrics() async {
        guard let source else { return }
        do { apply(try await source.metrics()) } catch { status = tr("DNS activity could not be read: %@", errorText(error)) }
    }

    // MARK: views of the data

    public var visibleEntries: [DNSLogEntry] {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return entries.filter { e in
            if errorsOnly && !e.outcome.isError { return false }
            if blockedOnly && e.outcome != .blocked { return false }
            if q.isEmpty { return true }
            let app = e.process.map(AppName.of) ?? ""
            return [
                e.name, app, e.process ?? "", e.resolver ?? "", e.dnsProtocol?.rawValue ?? "", e.message ?? "", e.answerSummary ?? "",
                e.outcome.rawValue, e.outcome.title, e.details
            ]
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
    /// Something was blocked, but nobody looked: the counts run always, the names are read only while a page shows them.
    public var blockedUnseen: Bool { topBlocked.isEmpty && (summary?.blockedCount ?? 0) > 0 }
    public var stale: Bool { snapshot?.stale ?? false }
    /// Which two minutes the numbers are of. A proxy that stopped leaves its last ones behind, and they can be of this morning.
    func period(proxyRuns: Bool) -> String {
        guard stale || !proxyRuns, let end = snapshot?.receivedAt else { return tr("What your apps looked up in the last 2 minutes.") }
        let today = Calendar.current.isDate(end, inSameDayAs: clock.now())
        return tr("What your apps looked up in the 2 minutes before %@.", end.formatted(date: today ? .omitted : .abbreviated, time: .shortened))
    }
    public var cards: [DNSResolverCard] {
        guard let r = snapshot?.report else { return [] }
        func card(_ kind: DNSResolverCard.Kind, _ m: DNSResolverMetrics?) -> DNSResolverCard? {
            guard let m else { return nil }
            return DNSResolverCard(
                kind: kind, endpoint: m.serverName ?? m.endpoint, dnsProtocol: m.dnsProtocol?.rawValue, completed: m.completionCount, succeeded: m.successCount,
                failed: m.failureCount, failovers: m.secondaryUsageCount,
                averageMilliseconds: m.averageResponseTime.map { $0 * 1000 }, maximumMilliseconds: m.maximumResponseTime.map { $0 * 1000 },
                running: m.runningCount, aborted: m.abortionCount,
                // The proxy never forgets its last error, so one of this morning would stand in red beside "100 % succeeded".
                lastError: m.failureCount > 0 ? m.lastError.map(DNSLogEntry.words(for:)) : nil)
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
        return [(tr("Exceptions"), s.exceptionRouteCount), (tr("The profile's DNS server"), s.profileRouteCount), (tr("DNS server"), s.baseRouteCount)].filter {
            $0.1 > 0
        }.map { (name: $0.0, count: $0.1) }
    }
    public var failovers: Int { cards.reduce(0) { $0 + $1.failovers } }
}
