import PolicyCore
import PolicyWire
import PortsTestSupport
import XCTest
@testable import OpenConnectionKit

/// When the monitor fetches what, and what a light poll leaves alone. Pinned before the model was split into a feed and a screen model.
@MainActor final class MonitorFeedBehaviourTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private func make(_ traffic: FakeTraffic) -> (MonitorScreenModel, ManualClock) {
        let m = MonitorScreenModel()
        let clock = ManualClock(now: start)
        m.feed.clock = clock
        m.feed.trafficSource = traffic
        m.geo.source = traffic
        var prefs = AppSettings.Monitor()
        prefs.range = .hour
        m.feed.readPreferences = { prefs }
        m.writePreferences = { prefs = $0 }
        return (m, clock)
    }
    private func geoSummary() throws -> TrafficGeoSummary {
        try FakeBackend.decode([
            "windowSeconds": 3600, "groupBy": "country", "groups": [] as [Any], "totalConnections": 0, "truncated": false, "databaseAvailable": true
        ])
    }

    func testALightPollKeepsTheConnectionsAndOnlyTheRecentSeriesMoves() async throws {
        let traffic = FakeTraffic()
        let (m, clock) = make(traffic)
        traffic.rows = [
            try FakeTraffic.row("a", process: "/usr/bin/curl", host: "a.example.com", domain: "example.com", lastSeen: Int64(start.timeIntervalSince1970))
        ]
        await m.refresh(background: true)
        XCTAssertEqual(m.feed.connections.map(\.id), ["a"])
        let chart = m.feed.chart
        let firstRecent = m.feed.recent.first?.date
        traffic.rows = []
        clock.advance(by: 5)
        await m.refresh(background: true)
        XCTAssertEqual(m.feed.connections.map(\.id), ["a"], "a light poll does not touch the list")
        XCTAssertEqual(m.feed.chart, chart)
        XCTAssertNotEqual(m.feed.recent.first?.date, firstRecent, "the series the menu bar draws moved")
    }

    func testTheMapRefreshesWithAnExplicitOrWatchedRefreshButNotALightPoll() async throws {
        let traffic = FakeTraffic()
        traffic.geo = try geoSummary()
        let (m, clock) = make(traffic)
        m.geo.visible = true
        await m.refresh(background: true)
        XCTAssertNil(traffic.lastGeoQuery, "no view watches, so a background poll leaves the map")
        clock.advance(by: 1)
        await m.refresh()
        XCTAssertNotNil(traffic.lastGeoQuery, "an explicit refresh reads the map")
        traffic.lastGeoQuery = nil
        m.feed.watch()
        clock.advance(by: 1)
        await m.refresh(background: true)
        XCTAssertNotNil(traffic.lastGeoQuery, "a watched poll reads the map")
        m.geo.visible = false
        traffic.lastGeoQuery = nil
        clock.advance(by: 1)
        await m.refresh()
        XCTAssertNil(traffic.lastGeoQuery, "a hidden map is not read")
    }

    func testWatchingForcesAFullFetchEvenInsideTheIdleWindowAndUnwatchNeverGoesBelowZero() async throws {
        let traffic = FakeTraffic()
        let (m, clock) = make(traffic)
        await m.refresh(background: true)
        XCTAssertEqual(traffic.connectionCalls, 1)
        m.feed.unwatch()
        XCTAssertEqual(m.feed.watchers, 0)
        m.feed.watch()
        m.feed.unwatch()
        clock.advance(by: 1)
        await m.refresh(background: true)
        XCTAssertEqual(traffic.connectionCalls, 2, "`watch` forgot the last full fetch, so the next poll is full")
        clock.advance(by: 1)
        await m.refresh(background: true)
        XCTAssertEqual(traffic.connectionCalls, 2, "and then the idle window applies again")
    }

    func testAFailedRefreshKeepsTheOldRowsAndSaysWhy() async throws {
        let traffic = FakeTraffic()
        let (m, clock) = make(traffic)
        traffic.rows = [
            try FakeTraffic.row("a", process: "/usr/bin/curl", host: "a.example.com", domain: "example.com", lastSeen: Int64(start.timeIntervalSince1970))
        ]
        await m.refresh()
        traffic.failure = StoreError.invalid("nope")
        clock.advance(by: 1)
        await m.refresh()
        XCTAssertEqual(m.feed.connections.map(\.id), ["a"])
        XCTAssertTrue(m.feed.status.hasPrefix("Statistics request failed"), m.feed.status)
        XCTAssertFalse(m.feed.busy)
    }

    func testHidingClearsTheRequestRefreshesAndReportsTheCount() async throws {
        try useShippedCatalogue()
        let traffic = FakeTraffic()
        let (m, _) = make(traffic)
        traffic.rows = [
            try FakeTraffic.row("a", process: "/usr/bin/curl", host: "a.example.com", domain: "example.com", lastSeen: Int64(start.timeIntervalSince1970))
        ]
        await m.refresh()
        let row = try XCTUnwrap(m.rows.first)
        m.pendingHide = row
        await m.hide(row)
        XCTAssertNil(m.pendingHide)
        XCTAssertEqual(traffic.hidden, ["a"])
        XCTAssertTrue(m.feed.connections.isEmpty, "the list was fetched again after the hide")
        XCTAssertEqual(m.feed.status, "Identifying details for 1 connection were removed from the service's statistics.")
        XCTAssertFalse(m.feed.busy)
    }

    func testAHideWithNoSourceSaysNotConnected() async throws {
        let m = MonitorScreenModel()
        await m.hide(MonitorRow(id: "x", level: .process, title: "x"))
        XCTAssertEqual(m.feed.status, "Not connected.")
    }
}
