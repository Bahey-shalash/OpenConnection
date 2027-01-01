import Foundation

// The destination list (history-store-design.md, section 5): which program talked to which server, kept for good. An optional agent
// call (invariants.md X14), authorized like `trafficConnections`.

/// The longest window of the statistics queries that take one: 1,000 years, in seconds. The store keeps data up to all time, so a
/// window is limited only to keep its arithmetic far from overflowing.
public enum TrafficWindow {
    public static let maximumSeconds: Int64 = 1_000 * 365 * 86_400
    /// How long the service keeps single connections after their last traffic. What was before is in the sums and the destinations only.
    public static let connectionSeconds: Int64 = 3 * 86_400
}

public struct TrafficDestinationsQuery: Codable, Sendable {
    public enum Sort: String, Codable, Sendable { case lastSeenDescending, totalBytesDescending, connectionsDescending, firstSeenAscending }
    @RequestVersion public var version = WireVersion.agent
    /// Pairs last seen within the last `windowSeconds` (1 ... `TrafficWindow.maximumSeconds`); nil means all time.
    public var windowSeconds: Int64? = nil
    /// The program's executable path, exactly.
    public var process: String? = nil
    /// A part of the server's name, in any case.
    public var hostContains: String? = nil
    /// `allowed` or `denied`: pairs with at least one connection of that outcome, their counters whole. Another value is refused.
    public var outcome: TrafficOutcome? = nil
    public var sort: Sort
    /// 1...1000, default 200.
    public var limit: Int
    /// 0...1,000,000.
    public var offset: Int
    /// Same rule as `TrafficConnectionsQuery.includeOtherUsers`.
    public var includeOtherUsers: Bool? = nil
    public init(sort: Sort = .lastSeenDescending, limit: Int = 200, offset: Int = 0) {
        self.sort = sort
        self.limit = limit
        self.offset = offset
    }
}

/// One program and server pair with what the service kept of it for good. The counters cover every connection of the pair that was
/// recorded and not hidden since the pair's first one, whatever window the query used to select it.
public struct TrafficDestinationRow: Codable, Equatable, Sendable {
    public var process: String
    public var host: String
    public var firstSeen: Int64
    public var lastSeen: Int64
    public var connections: UInt64
    public var allowed: UInt64
    public var denied: UInt64
    public var bytesIn: UInt64
    public var bytesOut: UInt64
    /// The rule of the pair's latest connection, when it matched one.
    public var ruleID: String? = nil
    /// The remote address of the pair's latest connection that had one.
    public var remoteAddress: String? = nil
    /// Whose pair this is. Set by the service on every row it returns.
    public var userID: UInt32? = nil
    /// Where `remoteAddress` is; set under the same rule as `TrafficConnectionRow.location`.
    public var location: TrafficLocation? = nil
    public init(
        process: String, host: String, firstSeen: Int64, lastSeen: Int64, connections: UInt64, allowed: UInt64, denied: UInt64, bytesIn: UInt64,
        bytesOut: UInt64, ruleID: String? = nil, remoteAddress: String? = nil, userID: UInt32? = nil, location: TrafficLocation? = nil
    ) {
        self.process = process
        self.host = host
        self.firstSeen = firstSeen
        self.lastSeen = lastSeen
        self.connections = connections
        self.allowed = allowed
        self.denied = denied
        self.bytesIn = bytesIn
        self.bytesOut = bytesOut
        self.ruleID = ruleID
        self.remoteAddress = remoteAddress
        self.userID = userID
        self.location = location
    }
}
