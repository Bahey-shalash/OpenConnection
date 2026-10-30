import Foundation

// The value types of the connection history on the wire: the provider's `ProviderReport` observation and the agent's `history`
// reply. They moved here from the history store's module with the same stored properties and coding keys, so their JSON is
// unchanged (history-store-design.md, section 2).

public enum HistoricalVerdict: String, Codable, Sendable { case allowed, denied, unknown }
public enum HistoryTransport: String, Codable, Sendable { case tcp, udp, icmp, other }
public enum HistoryDirection: String, Codable, Sendable { case incoming, outgoing }

/// Adapter-observed facts. This type does not authenticate caller claims or infer DNS verification.
public struct ConnectionDescriptor: Codable, Equatable, Sendable {
    public let flowID: String
    public let userID: UInt32
    public let processInstanceID: String
    public let executablePath: String
    public let remoteAddress: String
    public let remotePort: UInt16?
    public let verifiedHostnames: [String]
    public let assertedHostname: String?
    public let transport: HistoryTransport
    public let direction: HistoryDirection
    public let startedAt: Date
    public let historicalVerdict: HistoricalVerdict
    public let historicalRuleID: String?
    public init(
        flowID: String, userID: UInt32, processInstanceID: String, executablePath: String,
        remoteAddress: String, remotePort: UInt16? = nil, verifiedHostnames: [String] = [],
        assertedHostname: String? = nil, transport: HistoryTransport = .tcp,
        direction: HistoryDirection = .outgoing, startedAt: Date,
        historicalVerdict: HistoricalVerdict, historicalRuleID: String? = nil
    ) {
        self.flowID = flowID
        self.userID = userID
        self.processInstanceID = processInstanceID
        self.executablePath = executablePath
        self.remoteAddress = remoteAddress
        self.remotePort = remotePort
        self.verifiedHostnames = verifiedHostnames
        self.assertedHostname = assertedHostname
        self.transport = transport
        self.direction = direction
        self.startedAt = startedAt
        self.historicalVerdict = historicalVerdict
        self.historicalRuleID = historicalRuleID
    }
}

/// Bytes sent and received.
public struct TrafficCounter: Codable, Equatable, Sendable {
    public let sent: UInt64
    public let received: UInt64
    public init(sent: UInt64 = 0, received: UInt64 = 0) {
        self.sent = sent
        self.received = received
    }
}

/// One cumulative observation. Closed is terminal; sequence and observation time must not regress.
public struct TrafficObservation: Codable, Equatable, Sendable {
    public let sequence: UInt64
    public let observedAt: Date
    public let cumulative: TrafficCounter
    public let closed: Bool
    public init(sequence: UInt64, observedAt: Date, sent: UInt64, received: UInt64, closed: Bool = false) {
        self.sequence = sequence
        self.observedAt = observedAt
        cumulative = TrafficCounter(sent: sent, received: received)
        self.closed = closed
    }
}

/// The traffic of one timeline bucket: `start` and the bucket's tier (`recent`, `hour` or `day`).
public struct TimelineBucket: Codable, Equatable, Sendable {
    public let tierID: String
    public let start: Date
    public let traffic: TrafficCounter
    public init(tierID: String, start: Date, traffic: TrafficCounter) {
        self.tierID = tierID
        self.start = start
        self.traffic = traffic
    }
}

/// One reported connection: what it is, its latest observation and its own timeline.
public struct ConnectionRecord: Codable, Equatable, Sendable {
    public let descriptor: ConnectionDescriptor
    public let latest: TrafficObservation?
    public let timeline: [TimelineBucket]
    public init(descriptor: ConnectionDescriptor, latest: TrafficObservation?, timeline: [TimelineBucket]) {
        self.descriptor = descriptor
        self.latest = latest
        self.timeline = timeline
    }
}

/// The `history` reply: one user's connections, totals and timelines, the hidden part kept apart.
public struct UserHistorySnapshot: Codable, Equatable, Sendable {
    public let userID: UInt32
    public let totalTraffic: TrafficCounter
    public let hiddenTraffic: TrafficCounter
    public let connectionsOpened: UInt64
    public let hiddenConnections: UInt64
    public let connections: [ConnectionRecord]
    public let timeline: [TimelineBucket]
    public let hiddenTimeline: [TimelineBucket]
    public init(
        userID: UInt32, totalTraffic: TrafficCounter, hiddenTraffic: TrafficCounter, connectionsOpened: UInt64, hiddenConnections: UInt64,
        connections: [ConnectionRecord], timeline: [TimelineBucket], hiddenTimeline: [TimelineBucket]
    ) {
        self.userID = userID
        self.totalTraffic = totalTraffic
        self.hiddenTraffic = hiddenTraffic
        self.connectionsOpened = connectionsOpened
        self.hiddenConnections = hiddenConnections
        self.connections = connections
        self.timeline = timeline
        self.hiddenTimeline = hiddenTimeline
    }
}
