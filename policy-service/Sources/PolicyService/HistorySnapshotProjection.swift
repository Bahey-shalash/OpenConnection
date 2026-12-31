import Foundation
import PolicyWire
import TrafficStats

/// The legacy `history` reply, built from the one statistics store (history-store-design.md, section 2): the shape the retired
/// connection history store answered with, from the rows, ledgers and time series that replace it. Pure.
///
/// - Connections are the rows of `scope` that hold a report of the filter, so only reported flows are listed, by start time and then
///   flow ID. The verdict is the reported disposition; the rule is kept only when the service's decision agrees with it.
/// - `latest` is the last accepted report: its sequence and service time, the row's totals and whether the row is closed.
/// - Each flow's timeline is its ledger regrouped into the three tiers the old store kept, and the user's timelines are the `all`
///   and `hidden` series over the same tiers. A bucket is listed while `(index + 1) × step > now − span`, the old store's rule.
enum HistorySnapshotProjection {
    /// The old store's tiers: its name, bucket size and how long it kept a bucket.
    struct Tier: Sendable {
        let id: String
        let step: Int64
        let span: Int64
    }
    static let tiers = [Tier(id: "recent", step: 1, span: 300), Tier(id: "hour", step: 10, span: 3_600), Tier(id: "day", step: 60, span: 86_400)]
    /// More rows than one store keeps are never listed.
    static let rowLimit = 50_000

    /// The reply for `userID`, who sees the rows of `scope`, at `now` from the persistent store and, while recording is off, the live one.
    static func snapshot(userID: UInt32, scope: UserScope, store: TrafficHistory, live: TrafficHistory?, now: Int64) -> UserHistorySnapshot {
        var records: [ConnectionRecord] = []
        let rows = TrafficQueryMapping.connections(
            store, live: live, matching: ConnectionFilter(), sort: .firstSeenAscending, limit: rowLimit, offset: 0, scope: scope)
        for row in rows where row.report != nil {
            let ledger = [store, live].compactMap { $0?.ledger(of: row.connectionID, userID: row.userID) }.joined()
            records.append(record(row, ledger: Array(ledger), now: now))
        }
        records.sort { ($0.descriptor.startedAt, $0.descriptor.flowID) < ($1.descriptor.startedAt, $1.descriptor.flowID) }
        let all = TrafficQueryMapping.counters(store, live: live, kind: .all, scope: scope)
        let hidden = TrafficQueryMapping.counters(store, live: live, kind: .hidden, scope: scope)
        func series(_ kind: CounterKind) -> [TimelineBucket] {
            timeline(
                { tier, from in
                    TrafficQueryMapping.series(store, live: live, kind: kind, name: "", from: from, to: now, step: tier.step, fillGaps: false, scope: scope)
                }, now: now)
        }
        return UserHistorySnapshot(
            userID: userID, totalTraffic: counter(all), hiddenTraffic: counter(hidden), connectionsOpened: all.connections,
            hiddenConnections: hidden.connections, connections: records, timeline: series(.all), hiddenTimeline: series(.hidden))
    }

    private static func record(_ row: ConnectionSummary, ledger: [SeriesPoint], now: Int64) -> ConnectionRecord {
        let detail = row.detail
        let report = row.report ?? ReportState(disposition: .unknown, sequence: 0, reportedAt: row.lastSeen)
        let verdict: HistoricalVerdict = report.disposition == .allowed ? .allowed : report.disposition == .denied ? .denied : .unknown
        let descriptor = ConnectionDescriptor(
            flowID: row.connectionID, userID: row.userID, processInstanceID: detail?.processInstanceID ?? "", executablePath: row.codeIdentity,
            remoteAddress: row.remoteAddress ?? row.host ?? "", remotePort: row.remotePort == 0 ? nil : row.remotePort,
            verifiedHostnames: detail?.verifiedHostnames ?? [], assertedHostname: detail?.assertedHostname,
            transport: HistoryTransport(detail?.transport ?? .tcp),
            direction: HistoryDirection(detail?.direction ?? .outgoing), startedAt: date(detail?.startedAt ?? row.firstSeen), historicalVerdict: verdict,
            historicalRuleID: row.outcome == report.disposition ? row.ruleID : nil)
        let latest = TrafficObservation(
            sequence: report.sequence, observedAt: date(report.reportedAt), sent: row.bytesOut, received: row.bytesIn, closed: row.closedAt != nil)
        let flowTimeline = timeline({ tier, from in regroup(ledger, from: from, to: now, step: tier.step) }, now: now)
        return ConnectionRecord(descriptor: descriptor, latest: latest, timeline: flowTimeline)
    }

    /// The buckets of every tier, sorted by tier name and then start, as the old store listed them. Buckets without bytes are left
    /// out: the old store kept bytes only.
    private static func timeline(_ points: (Tier, Int64) -> [SeriesPoint], now: Int64) -> [TimelineBucket] {
        var buckets: [TimelineBucket] = []
        for tier in tiers {
            let from = floorDiv(now - tier.span, tier.step) * tier.step
            for point in points(tier, from) where point.counters.bytesIn > 0 || point.counters.bytesOut > 0 {
                buckets.append(TimelineBucket(tierID: tier.id, start: date(point.start), traffic: counter(point.counters)))
            }
        }
        return buckets.sorted { ($0.tierID, $0.start) < ($1.tierID, $1.start) }
    }

    /// A ledger's slots between `from` and `to`, summed per `step`.
    private static func regroup(_ ledger: [SeriesPoint], from: Int64, to: Int64, step: Int64) -> [SeriesPoint] {
        var slots: [Int64: Counters] = [:]
        for point in ledger where point.start >= from && point.start <= to {
            slots[floorDiv(point.start, step) * step, default: Counters()].add(point.counters)
        }
        return slots.map { SeriesPoint(start: $0.key, counters: $0.value) }
    }

    private static func counter(_ counters: Counters) -> TrafficCounter { TrafficCounter(sent: counters.bytesOut, received: counters.bytesIn) }
    private static func date(_ seconds: Int64) -> Date { Date(timeIntervalSince1970: TimeInterval(seconds)) }
    private static func floorDiv(_ a: Int64, _ b: Int64) -> Int64 { a >= 0 ? a / b : -((-a + b - 1) / b) }
}

// The store's words for how a connection went, as the wire's.
extension HistoryTransport {
    init(_ transport: FlowTransport) {
        switch transport {
        case .tcp: self = .tcp
        case .udp: self = .udp
        case .icmp: self = .icmp
        case .other: self = .other
        }
    }
}
extension HistoryDirection {
    init(_ direction: FlowDirection) { self = direction == .incoming ? .incoming : .outgoing }
}
