import PortsTestSupport
import XCTest
@testable import OpenConnectionKit

// MARK: dashboard widgets

final class DashboardLayoutTests: XCTestCase {
    func testPagingFollowsTileSizes() {
        let small = (0..<4).map { _ in DashboardWidget(.denied) }
        XCTAssertEqual(DashboardLayout.pages([]).count, 1)
        XCTAssertTrue(DashboardLayout.pages([]).first?.isEmpty == true)
        XCTAssertEqual(DashboardLayout.pages(small).map(\.count), [4])
        XCTAssertEqual(DashboardLayout.pages(small + [DashboardWidget(.sent)]).map(\.count), [4, 1])
        XCTAssertEqual(
            DashboardLayout.pages([DashboardWidget(.trafficVolume, .large), DashboardWidget(.sent, .large), DashboardWidget(.received)]).map(\.count), [2, 1],
            "two large tiles fill a page")
        XCTAssertEqual(
            DashboardLayout.pages([DashboardWidget(.sent), DashboardWidget(.trafficVolume, .large), DashboardWidget(.received)]).map(\.count), [2, 1],
            "a large tile starts a new row")
    }
    func testEditing() {
        var w = DashboardWidget.defaultArrangement
        w = DashboardLayout.remove(.blocked, from: w)
        XCTAssertFalse(w.contains { $0.kind == .blocked })
        w = DashboardLayout.add(.blocked, to: w)
        XCTAssertEqual(w.last?.kind, .blocked)
        XCTAssertEqual(DashboardLayout.add(.blocked, to: w), w, "no duplicates")
        w = DashboardLayout.resize(.blocked, to: .large, in: w)
        XCTAssertEqual(w.last?.size, .large)
        w = DashboardLayout.move(.blocked, by: -2, in: w)
        XCTAssertEqual(w.firstIndex { $0.kind == .blocked }, w.count - 3)
        XCTAssertEqual(DashboardLayout.move(.blocked, by: -99, in: w).first?.kind, .blocked)
        XCTAssertEqual(DashboardLayout.move(.sent, by: 1, in: w), w, "unknown widget")
        XCTAssertEqual(Set(WidgetKind.allCases).count, 8)
    }
    @MainActor func testDailySummaryAndBlockedCountFromTheMonitor() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let ts = Int64(now.timeIntervalSince1970)
        let t = FakeTraffic()
        let m = MonitorScreenModel()
        m.feed.trafficSource = t
        m.feed.clock = ManualClock(now: now)
        var prefs = AppSettings.Monitor()
        prefs.range = .all
        m.feed.readPreferences = { prefs }
        m.writePreferences = { prefs = $0 }
        m.feed.blocklistRuleIDs = { ["bl-1"] }
        t.rows = [
            try FakeTraffic.row("a", process: "/bin/a", host: "ads.example.net", domain: "example.net", outcome: .denied, rule: "bl-1", lastSeen: ts - 100),
            try FakeTraffic.row("b", process: "/bin/b", host: "x.example.net", domain: "example.net", outcome: .denied, rule: "user-rule", lastSeen: ts - 100),
            try FakeTraffic.row("c", process: "/bin/c", host: "old.example.net", domain: "example.net", outcome: .denied, rule: "bl-1", lastSeen: ts - 200_000)
        ]
        await m.refresh()
        XCTAssertEqual(m.feed.daily.blocked, 1, "only the blocklist denial of the last 24 hours")
        XCTAssertEqual(m.feed.daily.sent, 120)
        XCTAssertEqual(m.feed.daily.received, 1200)
    }
}
