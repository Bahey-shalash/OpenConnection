import AgentClient
import Foundation
import PolicyService
import PortsTestSupport
import Testing
import TrafficStats

@testable import OpenConnectionKit

/// The Monitor against a source that answers like the service: the rows, chart and totals come from its calls, and its errors are shown.
extension MonitorScreenModelTests {
    private var now: Date { Date(timeIntervalSince1970: 1_800_000_000) }

    private func make(_ traffic: FakeTraffic) -> MonitorScreenModel {
        let m = MonitorScreenModel()
        m.feed.trafficSource = traffic
        m.feed.clock = ManualClock(now: now)
        var prefs = AppSettings.Monitor()
        prefs.range = .hour
        m.feed.readPreferences = { prefs }
        m.writePreferences = { prefs = $0 }
        return m
    }

    @Test("a load goes on when the page that asked for it is left, and says nothing of being cancelled")
    func leavingThePageDoesNotBreakTheLoad() async throws {
        let t = FakeTraffic()
        t.geo = try GeoMapFakes.standard()
        let m = make(t)
        m.geo.source = t
        m.mapOnHome = true
        let page = Task { await m.refresh() }
        page.cancel()
        await page.value
        #expect(m.feed.hasData)
        #expect(m.geo.markers.count == 4)
        #expect(!m.geo.status.contains(errorText(CancellationError())))
    }

    @Test("the rows, chart and totals come from the traffic calls")
    func rowsChartAndTotalsComeFromTheTrafficCalls() async throws {
        let t = FakeTraffic()
        let ts = Int64(now.timeIntervalSince1970)
        t.rows = [
            try FakeTraffic.row(
                "1", process: "/Applications/A.app/Contents/MacOS/A", host: "api.example.com", domain: "example.com", rule: "r1", lastSeen: ts - 30,
                bytesIn: 1000, bytesOut: 100),
            try FakeTraffic.row("2", process: "/usr/bin/curl", host: "tracker.example.net", domain: "example.net", outcome: .denied, lastSeen: ts - 60)
        ]
        let m = make(t)
        await m.refresh()
        #expect(m.feed.hasData)
        #expect(m.rows.map(\.title).sorted() == ["A", "curl"])
        #expect(m.totals.received == 1000)
        #expect(m.totals.denied == 1)
        #expect(m.feed.hiddenConnections == 3)
        #expect(m.feed.hiddenTraffic.received == 900)
        #expect(m.feed.chart.count == 2)
        #expect(m.feed.chart.last?.received == 700)
        #expect(t.lastQuery?.seenSince == Int64(now.timeIntervalSince1970) - 3600, "the range becomes a seenSince bound")
        m.hierarchy = .domain
        #expect(Set(m.rows.map(\.title)) == ["example.com", "example.net"])
        #expect(m.recentlyDenied(now: now).map(\.processName) == ["curl"])
    }

    @Test("hiding uses the hide call and refreshes")
    func hidingUsesTheHideCallAndRefreshes() async throws {
        let t = FakeTraffic()
        let ts = Int64(now.timeIntervalSince1970)
        t.rows = [
            try FakeTraffic.row("a", process: "/usr/bin/curl", host: "x.example.com", domain: "example.com", lastSeen: ts - 5, bytesIn: 10),
            try FakeTraffic.row("b", process: "/usr/bin/curl", host: "y.example.com", domain: "example.com", lastSeen: ts - 6, bytesIn: 10)
        ]
        let m = make(t)
        await m.refresh()
        let row = try #require(m.rows.first)
        m.pendingHide = row
        await m.hide(row)
        #expect(Set(t.hidden) == ["a", "b"])
        #expect(m.rows.isEmpty)
        #expect(m.pendingHide == nil)
        #expect(m.feed.status.contains("2 connection"))
    }

    @Test("a service error is shown, not swallowed")
    func serviceErrorIsShownNotSwallowed() async {
        let t = FakeTraffic()
        t.failure = AgentClientError.service(.unavailable)
        let m = make(t)
        await m.refresh()
        #expect(!m.feed.hasData)
        #expect(m.feed.status.contains("does not offer"), "\(m.feed.status)")
    }

    @Test("the All range sends no lower bound")
    func allRangeSendsNoLowerBound() async {
        let t = FakeTraffic()
        let m = make(t)
        m.range = .all
        await m.refresh()
        #expect(t.lastQuery?.seenSince == nil)
    }

    @Test("Reset from an empty short range shows the usual range, and all the time only when that is empty too", arguments: [true, false])
    func resetLooksIntoTheUsualRangeFirst(usualRangeHasOne: Bool) async throws {
        let t = FakeTraffic()
        let m = make(t)
        m.range = .fiveMinutes
        await m.refresh()
        #expect(m.records.isEmpty)
        if usualRangeHasOne {
            let seen = Int64(now.timeIntervalSince1970) - 600
            t.rows = [try FakeTraffic.row("1", process: "/usr/bin/curl", host: "a.example", domain: "a.example", lastSeen: seen)]
        }
        let loads = t.connectionCalls
        m.reset()
        if usualRangeHasOne {
            await until("the usual range to load") { !m.records.isEmpty }
            #expect(m.range == AppSettings.Monitor().range)
        } else {
            await until("the range to open up") { m.range == .all }
            #expect(t.connectionCalls > loads, "the usual range was looked at")
        }
    }
}
