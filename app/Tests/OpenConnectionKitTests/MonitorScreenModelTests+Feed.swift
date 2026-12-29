import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import Testing
@testable import OpenConnectionKit

/// When the monitor fetches what, and what a light poll leaves alone. Pinned before the model was split into a feed and a screen model.
extension MonitorScreenModelTests {
    private var feedStart: Date { Date(timeIntervalSince1970: 1_800_000_000) }
    private func make(_ traffic: FakeTraffic) -> (MonitorScreenModel, ManualClock) {
        let m = MonitorScreenModel()
        let clock = ManualClock(now: feedStart)
        m.feed.clock = clock
        m.feed.trafficSource = traffic
        m.geo.source = traffic
        var prefs = AppSettings.Monitor()
        prefs.range = .hour
        m.feed.readPreferences = { prefs }
        m.writePreferences = { prefs = $0 }
        return (m, clock)
    }
    private func countrySummary() throws -> TrafficGeoSummary {
        try FakeBackend.decode([
            "windowSeconds": 3600, "groupBy": "country", "groups": [] as [Any], "totalConnections": 0, "truncated": false, "databaseAvailable": true
        ])
    }

    @Test("a light poll keeps the connections and only the recent series moves")
    func lightPollKeepsTheConnectionsAndOnlyTheRecentSeriesMoves() async throws {
        let traffic = FakeTraffic()
        let (m, clock) = make(traffic)
        traffic.rows = [
            try FakeTraffic.row("a", process: "/usr/bin/curl", host: "a.example.com", domain: "example.com", lastSeen: Int64(feedStart.timeIntervalSince1970))
        ]
        await m.refresh(background: true)
        #expect(m.feed.connections.map(\.id) == ["a"])
        let chart = m.feed.chart
        let firstRecent = m.feed.recent.first?.date
        traffic.rows = []
        clock.advance(by: 5)
        await m.refresh(background: true)
        #expect(m.feed.connections.map(\.id) == ["a"], "a light poll does not touch the list")
        #expect(m.feed.chart == chart)
        #expect(m.feed.recent.first?.date != firstRecent, "the series the menu bar draws moved")
    }

    @Test("the map refreshes with an explicit or watched refresh but not a light poll")
    func mapRefreshesWithAnExplicitOrWatchedRefreshButNotALightPoll() async throws {
        let traffic = FakeTraffic()
        traffic.geo = try countrySummary()
        let (m, clock) = make(traffic)
        m.geo.visible = true
        await m.refresh(background: true)
        #expect(traffic.lastGeoQuery == nil, "no view watches, so a background poll leaves the map")
        clock.advance(by: 1)
        await m.refresh()
        #expect(traffic.lastGeoQuery != nil, "an explicit refresh reads the map")
        traffic.lastGeoQuery = nil
        m.feed.watch()
        clock.advance(by: 1)
        await m.refresh(background: true)
        #expect(traffic.lastGeoQuery != nil, "a watched poll reads the map")
        m.geo.visible = false
        traffic.lastGeoQuery = nil
        clock.advance(by: 1)
        await m.refresh()
        #expect(traffic.lastGeoQuery == nil, "a hidden map is not read")
    }

    @Test("watching forces a full fetch even inside the idle window and unwatch never goes below zero")
    func watchingForcesAFullFetchEvenInsideTheIdleWindowAndUnwatchNeverGoesBelowZero() async {
        let traffic = FakeTraffic()
        let (m, clock) = make(traffic)
        await m.refresh(background: true)
        #expect(traffic.connectionCalls == 1)
        m.feed.unwatch()
        #expect(m.feed.watchers == 0)
        m.feed.watch()
        m.feed.unwatch()
        clock.advance(by: 1)
        await m.refresh(background: true)
        #expect(traffic.connectionCalls == 2, "`watch` forgot the last full fetch, so the next poll is full")
        clock.advance(by: 1)
        await m.refresh(background: true)
        #expect(traffic.connectionCalls == 2, "and then the idle window applies again")
    }

    @Test("a failed refresh keeps the old rows and says why")
    func failedRefreshKeepsTheOldRowsAndSaysWhy() async throws {
        let traffic = FakeTraffic()
        let (m, clock) = make(traffic)
        traffic.rows = [
            try FakeTraffic.row("a", process: "/usr/bin/curl", host: "a.example.com", domain: "example.com", lastSeen: Int64(feedStart.timeIntervalSince1970))
        ]
        #expect(!m.feed.statusIsRoutine, "not connected yet is worth a line")
        await m.refresh()
        #expect(m.feed.statusIsRoutine, "the window leaves the line out, in every language")
        traffic.failure = StoreError.invalid("nope")
        clock.advance(by: 1)
        await m.refresh()
        #expect(!m.feed.statusIsRoutine)
        #expect(m.feed.connections.map(\.id) == ["a"])
        #expect(m.feed.status.hasPrefix("The statistics could not be read"), "\(m.feed.status)")
        #expect(!m.feed.busy)
    }

    @Test("hiding clears the request, refreshes and reports the count", .shippedCatalogue())
    func hidingClearsTheRequestRefreshesAndReportsTheCount() async throws {
        let traffic = FakeTraffic()
        let (m, _) = make(traffic)
        traffic.rows = [
            try FakeTraffic.row("a", process: "/usr/bin/curl", host: "a.example.com", domain: "example.com", lastSeen: Int64(feedStart.timeIntervalSince1970))
        ]
        await m.refresh()
        let row = try #require(m.rows.first)
        m.pendingHide = row
        await m.hide(row)
        #expect(m.pendingHide == nil)
        #expect(traffic.hidden == ["a"])
        #expect(m.feed.connections.isEmpty, "the list was fetched again after the hide")
        #expect(m.feed.status == "Identifying details for 1 connection were removed from the service's statistics.")
        #expect(!m.feed.busy)
    }

    @Test("a hide with no source says not connected")
    func hideWithNoSourceSaysNotConnected() async {
        let m = MonitorScreenModel()
        await m.hide(MonitorRow(id: "x", level: .process, title: "x"))
        #expect(m.feed.status == "Not connected.")
    }
}
