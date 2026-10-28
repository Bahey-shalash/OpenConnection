import Foundation

public enum HistoryError: Error, Equatable, Sendable {
    case invalidInput(String), unknownFlow, identityConflict, staleObservation, counterRegression, counterOverflow
    case duplicateSequenceConflict, alreadyClosed, capacityExceeded, unauthorized, archiveInvalid, unsupportedVersion
}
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

public struct TrafficCounter: Codable, Equatable, Sendable {
    public let sent: UInt64
    public let received: UInt64
    public init(sent: UInt64 = 0, received: UInt64 = 0) {
        self.sent = sent
        self.received = received
    }
    func adding(_ other: Self) throws -> Self {
        let (s, so) = sent.addingReportingOverflow(other.sent)
        let (r, ro) = received.addingReportingOverflow(other.received)
        guard !so && !ro else { throw HistoryError.counterOverflow }
        return Self(sent: s, received: r)
    }
    func delta(from prior: Self) throws -> Self {
        guard sent >= prior.sent, received >= prior.received else { throw HistoryError.counterRegression }
        return Self(sent: sent - prior.sent, received: received - prior.received)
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

public struct TimelineTier: Codable, Equatable, Sendable {
    public let id: String
    public let intervalSeconds: UInt32
    public let retentionSeconds: UInt32
    public init(id: String, intervalSeconds: UInt32, retentionSeconds: UInt32) {
        self.id = id
        self.intervalSeconds = intervalSeconds
        self.retentionSeconds = retentionSeconds
    }
}
public struct HistoryLimits: Codable, Equatable, Sendable {
    public var maximumVisibleFlows: Int
    public var maximumHiddenBaselines: Int
    public var maximumUsers: Int
    public var maximumTimelineBuckets: Int
    public var closedDetailRetentionSeconds: UInt32
    public var tiers: [TimelineTier]
    public init(
        maximumVisibleFlows: Int = 10_000, maximumHiddenBaselines: Int = 10_000,
        maximumUsers: Int = 64, maximumTimelineBuckets: Int = 100_000, closedDetailRetentionSeconds: UInt32 = 86_400,
        tiers: [TimelineTier] = [
            TimelineTier(id: "recent", intervalSeconds: 1, retentionSeconds: 300),
            TimelineTier(id: "hour", intervalSeconds: 10, retentionSeconds: 3_600),
            TimelineTier(id: "day", intervalSeconds: 60, retentionSeconds: 86_400)
        ]
    ) {
        self.maximumVisibleFlows = maximumVisibleFlows
        self.maximumHiddenBaselines = maximumHiddenBaselines
        self.maximumUsers = maximumUsers
        self.maximumTimelineBuckets = maximumTimelineBuckets
        self.closedDetailRetentionSeconds = closedDetailRetentionSeconds
        self.tiers = tiers
    }
}
public struct TimelineBucket: Codable, Equatable, Sendable {
    public let tierID: String
    public let start: Date
    public let traffic: TrafficCounter
}
public struct ConnectionRecord: Codable, Equatable, Sendable {
    public let descriptor: ConnectionDescriptor
    public let latest: TrafficObservation?
    public let timeline: [TimelineBucket]
}
public struct UserHistorySnapshot: Codable, Equatable, Sendable {
    public let userID: UInt32
    public let totalTraffic: TrafficCounter
    public let hiddenTraffic: TrafficCounter
    public let connectionsOpened: UInt64
    public let hiddenConnections: UInt64
    public let connections: [ConnectionRecord]
    public let timeline: [TimelineBucket]
    public let hiddenTimeline: [TimelineBucket]
}

/// Current policy is an independent presentation projection; it never rewrites history.
public struct CurrentRuleProjection: Sendable {
    public let currentRuleID: String?
    public let currentVerdict: HistoricalVerdict
    public init(currentRuleID: String?, currentVerdict: HistoricalVerdict) {
        self.currentRuleID = currentRuleID
        self.currentVerdict = currentVerdict
    }
}
public struct ComparedConnection: Sendable {
    public let historical: ConnectionRecord
    public let currentPolicy: CurrentRuleProjection?
    public init(historical: ConnectionRecord, currentPolicy: CurrentRuleProjection?) {
        self.historical = historical
        self.currentPolicy = currentPolicy
    }
}
