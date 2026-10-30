import Foundation

/// One pair of the destination table as a query returns it: a program and a server, with what the store kept of it for good.
public struct DestinationSummary: Sendable, Equatable {
    public var codeIdentity: String
    public var host: String
    public var firstSeen: Int64
    public var lastSeen: Int64
    public var connections: UInt64
    public var allowed: UInt64
    public var denied: UInt64
    public var bytesIn: UInt64
    public var bytesOut: UInt64
    /// The rule of the latest connection of the pair, when it matched one.
    public var ruleID: String?
    /// The remote address of the latest connection of the pair that had one, for the map.
    public var remoteAddress: String?
    /// Owner of the pair. 0 for events recorded without a user.
    public var userID: UInt32 = 0
}

/// Which pairs a destination query lists. Every given field must match.
public struct DestinationFilter: Sendable {
    /// The program's executable path, exactly.
    public var codeIdentity: String?
    /// A part of the server's name, in any case.
    public var hostContains: String?
    /// Pairs that have at least one connection with this outcome. Their counters are shown whole.
    public var outcome: Outcome?
    /// Pairs last seen at or after this time (Unix seconds).
    public var seenSince: Int64?
    public init() {}
}

public enum DestinationSort: Sendable { case lastSeenDescending, totalBytesDescending, connectionsDescending, firstSeenAscending }

extension UserTrafficHistory {
    private func matches(_ key: DestinationTable.Key, _ entry: DestinationTable.Entry, _ filter: DestinationFilter) -> Bool {
        if let seenSince = filter.seenSince, entry.lastSeen < seenSince { return false }
        switch filter.outcome {
        case .allowed?: if entry.counters.allowed == 0 { return false }
        case .denied?: if entry.counters.denied == 0 { return false }
        default: break
        }
        if let process = filter.codeIdentity, name(of: key.process) != process { return false }
        if let part = filter.hostContains, !name(of: key.host).localizedCaseInsensitiveContains(part) { return false }
        return true
    }

    /// The pairs of the destination table that match, ordered and paged. Equal values are ordered by program and then server name.
    public func destinations(
        matching filter: DestinationFilter = DestinationFilter(), sort: DestinationSort = .lastSeenDescending, limit: Int = 500, offset: Int = 0
    ) -> [DestinationSummary] {
        guard offset >= 0, limit > 0 else { return [] }
        let rows = destinations.entries.filter { matches($0.key, $0.value, filter) }.map { key, entry in
            DestinationSummary(
                codeIdentity: name(of: key.process), host: name(of: key.host), firstSeen: entry.firstSeen, lastSeen: entry.lastSeen,
                connections: entry.counters.connections, allowed: entry.counters.allowed, denied: entry.counters.denied, bytesIn: entry.counters.bytesIn,
                bytesOut: entry.counters.bytesOut, ruleID: entry.ruleKey == Self.none ? nil : name(of: entry.ruleKey), remoteAddress: entry.address)
        }
        return Array(rows.sorted { DestinationSummary.precedes($0, $1, by: sort) }.dropFirst(offset).prefix(limit))
    }
}

extension DestinationSummary {
    /// Bytes in both directions, saturating.
    public var totalBytes: UInt64 { Counters(bytesIn: bytesIn, bytesOut: bytesOut).totalBytes }

    /// Whether `a` comes before `b`: by the sort's value, then program, server and user.
    static func precedes(_ a: DestinationSummary, _ b: DestinationSummary, by sort: DestinationSort) -> Bool {
        func ordered<Value: Comparable>(_ x: Value, _ y: Value) -> Bool {
            x != y ? x < y : (a.codeIdentity, a.host, a.userID) < (b.codeIdentity, b.host, b.userID)
        }
        switch sort {
        case .lastSeenDescending: return ordered(b.lastSeen, a.lastSeen)
        case .firstSeenAscending: return ordered(a.firstSeen, b.firstSeen)
        case .totalBytesDescending: return ordered(b.totalBytes, a.totalBytes)
        case .connectionsDescending: return ordered(b.connections, a.connections)
        }
    }
}

extension TrafficHistory {
    /// The destination table for the list and the map: the pairs of one user or of all of them, each carrying its owner. Hidden
    /// connections have left their pairs' counters.
    public func destinations(
        matching filter: DestinationFilter = DestinationFilter(), sort: DestinationSort = .lastSeenDescending, limit: Int = 500, offset: Int = 0,
        scope: UserScope = .all
    ) -> [DestinationSummary] {
        guard offset >= 0, limit > 0 else { return [] }
        let want = offset > Int.max - limit ? Int.max : offset + limit
        var rows: [DestinationSummary] = []
        for (user, partition) in targets(scope) {
            var part = partition.destinations(matching: filter, sort: sort, limit: want)
            for i in part.indices { part[i].userID = user }
            rows += part
        }
        rows.sort { DestinationSummary.precedes($0, $1, by: sort) }
        return Array(rows.dropFirst(offset).prefix(limit))
    }
}
