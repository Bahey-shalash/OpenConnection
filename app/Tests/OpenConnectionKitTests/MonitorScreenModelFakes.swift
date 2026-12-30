import Foundation
import PolicyService
import PolicyWire
import PortsTestSupport
@testable import OpenConnectionKit

/// A traffic source that answers like the service: the connection list holds only rows seen since the range starts.
final class WindowedTraffic: TrafficSource, @unchecked Sendable {
    let base = FakeTraffic()
    func overview() async throws -> TrafficOverview { try await base.overview() }
    func connections(_ query: TrafficConnectionsQuery) async throws -> [TrafficConnectionRow] {
        try await base.connections(query).filter { $0.lastSeen >= (query.seenSince ?? .min) }
    }
    func series(_ query: TrafficSeriesQuery) async throws -> [TrafficSeriesPoint] { try await base.series(query) }
    func hide(flowIDs: [String]) async throws -> HideResult { try await base.hide(flowIDs: flowIDs) }
    func geoSummary(_ query: TrafficGeoSummaryQuery) async throws -> TrafficGeoSummary { try await base.geoSummary(query) }
}

/// A traffic source that honours `limit`, `offset`, `seenSince` and `outcome` like the service.
final class PagedTraffic: TrafficSource, @unchecked Sendable {
    let base = FakeTraffic()
    var rows: [TrafficConnectionRow] {
        get { base.rows }
        set { base.rows = newValue }
    }
    func overview() async throws -> TrafficOverview { try await base.overview() }
    /// How often the day's denials were asked for.
    private(set) var denialRequests = 0
    func connections(_ query: TrafficConnectionsQuery) async throws -> [TrafficConnectionRow] {
        if query.outcome == .denied { denialRequests += 1 }
        let matching = base.rows.filter { row in row.lastSeen >= (query.seenSince ?? .min) && (query.outcome.map { $0 == row.outcome } ?? true) }
        return Array(matching.dropFirst(query.offset).prefix(query.limit))
    }
    func series(_ query: TrafficSeriesQuery) async throws -> [TrafficSeriesPoint] { try await base.series(query) }
    func hide(flowIDs: [String]) async throws -> HideResult { try await base.hide(flowIDs: flowIDs) }
    func geoSummary(_ query: TrafficGeoSummaryQuery) async throws -> TrafficGeoSummary { try await base.geoSummary(query) }
}
