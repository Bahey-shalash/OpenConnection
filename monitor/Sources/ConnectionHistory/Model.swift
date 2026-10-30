import Foundation
import PolicyWire

public enum HistoryError: Error, Equatable, Sendable {
    case invalidInput(String), unknownFlow, identityConflict, staleObservation, counterRegression, counterOverflow
    case duplicateSequenceConflict, alreadyClosed, capacityExceeded, unauthorized, archiveInvalid, unsupportedVersion
}
// The connection, observation and snapshot values live in `PolicyWire` (HistoryWire.swift); the store keeps its errors, limits and
// the checked counter arithmetic here.

/// Checked arithmetic on the wire counter: the store refuses an overflow and a counter that went backwards.
extension TrafficCounter {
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
