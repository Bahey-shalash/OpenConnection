import PortsTestSupport
import XCTest
import PolicyService
@testable import OpenConnectionKit
import PolicyWire

/// The dashboard's "Blocked / 24h" count.
@MainActor final class MonitorBlockedCountTests: XCTestCase {
    /// A traffic source that answers like the service: the connection list holds only rows seen since the range starts.
    private final class WindowedTraffic: TrafficSource, @unchecked Sendable {
        let base = FakeTraffic()
        func overview() async throws -> TrafficOverview { try await base.overview() }
        func connections(_ query: TrafficConnectionsQuery) async throws -> [TrafficConnectionRow] {
            try await base.connections(query).filter { $0.lastSeen >= (query.seenSince ?? .min) }
        }
        func series(_ query: TrafficSeriesQuery) async throws -> [TrafficSeriesPoint] { try await base.series(query) }
        func hide(flowIDs: [String]) async throws -> HideResult { try await base.hide(flowIDs: flowIDs) }
        func geoSummary(_ query: TrafficGeoSummaryQuery) async throws -> TrafficGeoSummary { try await base.geoSummary(query) }
    }
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func refreshed(range: MonitorRange) async throws -> MonitorScreenModel {
        let ts = Int64(now.timeIntervalSince1970)
        let traffic = WindowedTraffic()
        traffic.base.rows = [
            try FakeTraffic.row(
                "recent", process: "/bin/a", host: "ads.example.net", domain: "example.net", outcome: .denied, rule: "bl-1", lastSeen: ts - 100),
            try FakeTraffic.row(
                "hours", process: "/bin/b", host: "t.example.net", domain: "example.net", outcome: .denied, rule: "bl-1", lastSeen: ts - 5 * 3_600)
        ]
        let model = MonitorScreenModel()
        model.feed.trafficSource = traffic
        model.feed.clock = ManualClock(now: now)
        var prefs = AppSettings.Monitor()
        prefs.range = range
        model.feed.readPreferences = { prefs }
        model.writePreferences = { prefs = $0 }
        model.feed.blocklistRuleIDs = { ["bl-1"] }
        await model.refresh()
        return model
    }

    /// Pins invariants.md K15: with the range at 24 hours or more the count is the blocklist denials of the last 24 hours.
    func testTheCountIsTheBlocklistDenialsOfTheLastDayWhenTheRangeCoversIt() async throws {
        let model = try await refreshed(range: .day)
        XCTAssertEqual(model.feed.daily.blocked, 2)
    }

    /// Pins invariants.md K15 (BUG-MDL-02): a short monitor range should not shrink the 24-hour count.
    func testTheCountShouldNotDependOnTheMonitorRange() async throws {
        let model = try await refreshed(range: .hour)
        XCTAssertEqual(model.records.count, 1, "the hour range lists only the recent denial")
        XCTAssertEqual(model.feed.daily.blocked, 2, "a denial 5 hours ago is still inside the last 24 hours")
    }

    /// BUG-MDL-02: the count is not cut by the row limit of the list either. 1,500 blocklist denials, a list limited to 1,000.
    func testTheCountIsNotCutByTheRowLimitOfTheList() async throws {
        let ts = Int64(now.timeIntervalSince1970)
        let traffic = PagedTraffic()
        traffic.rows = try (0..<1_500).map {
            try FakeTraffic.row(
                "d\($0)", process: "/bin/a", host: "ads.example.net", domain: "example.net", outcome: .denied, rule: "bl-1", lastSeen: ts - Int64($0))
        }
        let model = MonitorScreenModel()
        model.feed.trafficSource = traffic
        model.feed.clock = ManualClock(now: now)
        model.feed.blocklistRuleIDs = { ["bl-1"] }
        await model.refresh()
        XCTAssertEqual(model.feed.connections.count, 1_000, "the list is limited")
        XCTAssertEqual(model.feed.daily.blocked, 1_500)
    }

    /// A traffic source that honours `limit`, `offset`, `seenSince` and `outcome` like the service.
    private final class PagedTraffic: TrafficSource, @unchecked Sendable {
        let base = FakeTraffic()
        var rows: [TrafficConnectionRow] {
            get { base.rows }
            set { base.rows = newValue }
        }
        func overview() async throws -> TrafficOverview { try await base.overview() }
        func connections(_ query: TrafficConnectionsQuery) async throws -> [TrafficConnectionRow] {
            let matching = base.rows.filter { row in row.lastSeen >= (query.seenSince ?? .min) && (query.outcome.map { $0 == row.outcome } ?? true) }
            return Array(matching.dropFirst(query.offset).prefix(query.limit))
        }
        func series(_ query: TrafficSeriesQuery) async throws -> [TrafficSeriesPoint] { try await base.series(query) }
        func hide(flowIDs: [String]) async throws -> HideResult { try await base.hide(flowIDs: flowIDs) }
        func geoSummary(_ query: TrafficGeoSummaryQuery) async throws -> TrafficGeoSummary { try await base.geoSummary(query) }
    }
}
