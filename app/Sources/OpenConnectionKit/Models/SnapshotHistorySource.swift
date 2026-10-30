import Foundation
import PolicyWire

/// Builds a `history` reply directly, for the demonstration and the tests, in the shape the service answers it: each report's bytes
/// in the timeline's three tiers (`recent` 1 s for 5 minutes, `hour` 10 s for an hour, `day` 1 minute for a day), kept while
/// `(index + 1) × step > now − span`.
public struct HistorySnapshotBuilder: Sendable {
    private static let tiers: [(id: String, step: TimeInterval, span: TimeInterval)] = [("recent", 1, 300), ("hour", 10, 3_600), ("day", 60, 86_400)]

    public let userID: UInt32
    private var records: [(descriptor: ConnectionDescriptor, reports: [TrafficObservation])] = []

    public init(userID: UInt32) { self.userID = userID }

    /// A connection and the filter's reports of it, in order (cumulative counters, as the filter sends them).
    public mutating func add(_ descriptor: ConnectionDescriptor, reports: [TrafficObservation] = []) { records.append((descriptor, reports)) }

    public func snapshot(now: Date) -> UserHistorySnapshot {
        var total = TrafficCounter()
        var all: [String: TrafficCounter] = [:]
        var connections: [ConnectionRecord] = []
        for record in records where record.descriptor.userID == userID {
            var previous = TrafficCounter()
            var own: [String: TrafficCounter] = [:]
            for report in record.reports {
                let now = report.cumulative
                let delta = TrafficCounter(
                    sent: now.sent > previous.sent ? now.sent - previous.sent : 0,
                    received: now.received > previous.received ? now.received - previous.received : 0)
                previous = now
                guard delta.sent > 0 || delta.received > 0 else { continue }
                total = Self.sum(total, delta)
                for key in Self.keys(report.observedAt) {
                    own[key] = Self.sum(own[key] ?? TrafficCounter(), delta)
                    all[key] = Self.sum(all[key] ?? TrafficCounter(), delta)
                }
            }
            connections.append(ConnectionRecord(descriptor: record.descriptor, latest: record.reports.last, timeline: Self.timeline(own, now: now)))
        }
        connections.sort { ($0.descriptor.startedAt, $0.descriptor.flowID) < ($1.descriptor.startedAt, $1.descriptor.flowID) }
        return UserHistorySnapshot(
            userID: userID, totalTraffic: total, hiddenTraffic: TrafficCounter(), connectionsOpened: UInt64(connections.count), hiddenConnections: 0,
            connections: connections, timeline: Self.timeline(all, now: now), hiddenTimeline: [])
    }

    private static func keys(_ date: Date) -> [String] {
        tiers.map { "\($0.id)|\(Int64((date.timeIntervalSince1970 / $0.step).rounded(.down)))" }
    }

    private static func timeline(_ counters: [String: TrafficCounter], now: Date) -> [TimelineBucket] {
        counters.compactMap { key, traffic -> TimelineBucket? in
            let parts = key.split(separator: "|")
            guard let tier = tiers.first(where: { $0.id == parts[0] }), let index = Double(parts[1]) else { return nil }
            guard (index + 1) * tier.step > now.timeIntervalSince1970 - tier.span else { return nil }
            return TimelineBucket(tierID: tier.id, start: Date(timeIntervalSince1970: index * tier.step), traffic: traffic)
        }.sorted { ($0.tierID, $0.start) < ($1.tierID, $1.start) }
    }

    static func sum(_ a: TrafficCounter, _ b: TrafficCounter) -> TrafficCounter { TrafficCounter(sent: a.sent &+ b.sent, received: a.received &+ b.received) }
}

/// A history held in memory (`HistorySnapshotBuilder`), for the demonstration and the tests. It answers its viewer only: another
/// user's snapshot is empty. Hiding moves a connection's traffic and timeline to the hidden part, as the service does.
public actor SnapshotHistorySource: HistorySource {
    private var snapshot: UserHistorySnapshot
    private let viewer: UInt32

    public init(snapshot: UserHistorySnapshot, viewer: UInt32) {
        self.snapshot = snapshot
        self.viewer = viewer
    }

    public func fetchHistory() async throws -> UserHistorySnapshot {
        guard snapshot.userID == viewer else {
            return UserHistorySnapshot(
                userID: viewer, totalTraffic: TrafficCounter(), hiddenTraffic: TrafficCounter(), connectionsOpened: 0, hiddenConnections: 0, connections: [],
                timeline: [], hiddenTimeline: [])
        }
        return snapshot
    }

    public func hide(flowID: String) async throws {
        guard snapshot.userID == viewer, let index = snapshot.connections.firstIndex(where: { $0.descriptor.flowID == flowID }) else { return }
        var connections = snapshot.connections
        let hidden = connections.remove(at: index)
        var timeline = Dictionary(snapshot.hiddenTimeline.map { ("\($0.tierID)|\($0.start.timeIntervalSince1970)", $0) }, uniquingKeysWith: { a, _ in a })
        for bucket in hidden.timeline {
            let key = "\(bucket.tierID)|\(bucket.start.timeIntervalSince1970)"
            let traffic = HistorySnapshotBuilder.sum(timeline[key]?.traffic ?? TrafficCounter(), bucket.traffic)
            timeline[key] = TimelineBucket(tierID: bucket.tierID, start: bucket.start, traffic: traffic)
        }
        snapshot = UserHistorySnapshot(
            userID: snapshot.userID, totalTraffic: snapshot.totalTraffic,
            hiddenTraffic: HistorySnapshotBuilder.sum(snapshot.hiddenTraffic, hidden.latest?.cumulative ?? TrafficCounter()),
            connectionsOpened: snapshot.connectionsOpened, hiddenConnections: snapshot.hiddenConnections + 1, connections: connections,
            timeline: snapshot.timeline, hiddenTimeline: timeline.values.sorted { ($0.tierID, $0.start) < ($1.tierID, $1.start) })
    }
}
