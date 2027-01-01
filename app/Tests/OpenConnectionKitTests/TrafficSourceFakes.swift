import AgentClient
import Foundation
import PolicyService
import PolicyWire
@testable import OpenConnectionKit

/// A traffic source that answers like the service, with the rows, the failure and the last query a test sets or reads.
final class FakeTraffic: TrafficSource, @unchecked Sendable {
    private let lock = NSLock()
    var rows: [TrafficConnectionRow] = []
    var hidden: [String] = []
    var failure: (any Error)?
    func overview() async throws -> TrafficOverview {
        var overview: TrafficOverview = try FakeBackend.decode([
            "all": totals(rows), "hidden": totals([], conns: 3, bytesIn: 900, bytesOut: 100), "activeConnections": 1, "watermark": 0
        ])
        overview.seenPrograms = lock.withLock { seen?.revision }
        return overview
    }
    func totals(_ r: [TrafficConnectionRow], conns: Int? = nil, bytesIn: UInt64? = nil, bytesOut: UInt64? = nil) -> [String: Any] {
        [
            "bytesIn": bytesIn ?? r.reduce(0) { $0 + $1.bytesIn }, "bytesOut": bytesOut ?? r.reduce(0) { $0 + $1.bytesOut }, "connections": conns ?? r.count,
            "allowed": 0, "denied": 0
        ]
    }
    /// The service's list of places. `destinations` answers it the way the service does: newest first, one page at a time.
    var destinationRows: [TrafficDestinationRow] = []
    var destinationQueries: [TrafficDestinationsQuery] = []
    /// Holds an answer back that has its rows already.
    var beforeDestinationsAnswer: (@Sendable () async -> Void)?
    func destinations(_ query: TrafficDestinationsQuery) async throws -> [TrafficDestinationRow] {
        let (rows, f): ([TrafficDestinationRow], (any Error)?) = lock.withLock {
            destinationQueries.append(query)
            return (destinationRows.sorted { $0.lastSeen > $1.lastSeen }, failure)
        }
        await beforeDestinationsAnswer?()
        if let f { throw f }
        return Array(rows.dropFirst(query.offset).prefix(query.limit))
    }
    var activity: TrafficNewActivity?
    var lastActivityQuery: TrafficNewActivityQuery?
    func newActivity(_ query: TrafficNewActivityQuery) async throws -> TrafficNewActivity {
        try lock.withLock {
            lastActivityQuery = query
            guard let activity else { throw StoreError.invalid("No update of this program was seen") }
            return activity
        }
    }
    var lastQuery: TrafficConnectionsQuery?
    var connectionCalls = 0
    var geo: TrafficGeoSummary?
    var lastGeoQuery: TrafficGeoSummaryQuery?
    func geoSummary(_ query: TrafficGeoSummaryQuery) async throws -> TrafficGeoSummary {
        try Task.checkCancellation()  // as the connection to the service does
        let (g, f): (TrafficGeoSummary?, (any Error)?) = lock.withLock {
            lastGeoQuery = query
            return (geo, failure)
        }
        if let f { throw f }
        guard let g else { throw StoreError.invalid("no summary") }
        return g
    }
    func connections(_ query: TrafficConnectionsQuery) async throws -> [TrafficConnectionRow] {
        try Task.checkCancellation()
        let f: (any Error)? = lock.withLock {
            lastQuery = query
            connectionCalls += 1
            return failure
        }
        if let f { throw f }
        guard narrowsAndCuts else { return rows }
        let wanted = rows.filter { row in
            (query.outcome.map { row.outcome == $0 } ?? true) && (query.process.map { row.process == $0 } ?? true)
                && (query.hostContains.map { row.host?.localizedCaseInsensitiveContains($0) ?? false } ?? true)
                && (query.direction.map { row.direction == $0 } ?? true)
                && (query.text.map { text in
                    [row.process, row.host, row.remoteAddress].contains { $0?.localizedCaseInsensitiveContains(text) ?? false }
                } ?? true)
        }
        return Array(wanted.sorted { $0.lastSeen > $1.lastSeen }.dropFirst(query.offset).prefix(query.limit))
    }
    /// Answers `connections` as the service does: what the query asks for, newest first, one page.
    var narrowsAndCuts = false
    var seriesDenied = 0
    var seriesCalls = 0
    var seriesQueries: [TrafficSeriesQuery] = []
    var seriesFailure: (any Error)?
    /// Periods start at multiples of their length, as the service's do, and not at the moment that was asked for.
    var alignsSeries = false
    func series(_ query: TrafficSeriesQuery) async throws -> [TrafficSeriesPoint] {
        let refused: (any Error)? = lock.withLock {
            seriesCalls += 1
            seriesQueries.append(query)
            return seriesFailure
        }
        if let refused { throw refused }
        let start = alignsSeries ? query.from / query.step * query.step : query.from
        return [
            try FakeBackend.decode(["start": start, "totals": totals([], conns: 1, bytesIn: 500, bytesOut: 50).merging(["denied": seriesDenied]) { $1 }]),
            try FakeBackend.decode(["start": start + query.step, "totals": totals([], conns: 1, bytesIn: 700, bytesOut: 70)])
        ]
    }
    /// The answer to `top`, nil for a service that refuses.
    var ranks: [TrafficRank]?
    var topQueries: [TrafficTopQuery] = []
    func top(_ query: TrafficTopQuery) async throws -> [TrafficRank] {
        try lock.withLock {
            topQueries.append(query)
            guard let ranks else { throw StoreError.invalid("no sums") }
            return ranks
        }
    }
    /// What `seenPrograms` answers a caller that knows nothing, nil for a service from before that call.
    var seen: SeenProgramsReply?
    var seenQueries: [UUID?] = []
    func seenPrograms(_ query: SeenProgramsQuery) async throws -> SeenProgramsReply {
        try lock.withLock {
            seenQueries.append(query.known)
            guard let seen else { throw StoreError.invalid("no such call") }
            return query.known == seen.revision ? SeenProgramsReply(revision: seen.revision, programs: nil) : seen
        }
    }
    func hide(flowIDs: [String]) async throws -> HideResult {
        lock.withLock {
            hidden += flowIDs
            rows.removeAll { flowIDs.contains($0.connectionID) }
        }
        return try FakeBackend.decode(["hiddenInTraffic": flowIDs.count, "hiddenInHistory": 0])
    }
    static func row(
        _ id: String, process: String, host: String?, domain: String?, outcome: TrafficOutcome = .allowed, rule: String? = nil, lastSeen: Int64,
        bytesIn: UInt64 = 0,
        bytesOut: UInt64 = 0, location: [String: Any]? = nil, address: String = "203.0.113.5"
    ) throws -> TrafficConnectionRow {
        var json: [String: Any] = [
            "connectionID": id, "process": process, "remotePort": 443, "outcome": outcome.rawValue, "firstSeen": lastSeen - 5, "lastSeen": lastSeen,
            "bytesIn": bytesIn,
            "bytesOut": bytesOut, "remoteAddress": address
        ]
        if let location { json["location"] = location }
        if let host { json["host"] = host }
        if let domain { json["domain"] = domain }
        if let rule { json["ruleID"] = rule }
        return try FakeBackend.decode(json)
    }
}
