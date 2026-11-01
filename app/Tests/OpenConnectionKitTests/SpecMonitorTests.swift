import PortsTestSupport
import XCTest
import TrafficStats
@testable import OpenConnectionKit
import PolicyWire

@MainActor final class SpecMonitorTests: XCTestCase {
    override func setUp() async throws { RegistrableDomain.use(PublicSuffixList.bundled) }
    override func tearDown() async throws { RegistrableDomain.use(nil) }
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func model(_ conns: [MonitorConnection]) async -> MonitorScreenModel {
        let t = FakeTraffic()
        let m = MonitorScreenModel()
        m.feed.trafficSource = t
        m.feed.clock = ManualClock(now: now)
        var prefs = AppSettings.Monitor()
        prefs.range = .all
        m.feed.readPreferences = { prefs }
        m.writePreferences = { prefs = $0 }
        t.rows = conns.map { c in
            (try? FakeTraffic.row(
                c.id, process: c.processPath, host: c.host, domain: c.domain, outcome: TrafficOutcome(rawValue: c.outcome.rawValue), rule: c.ruleID,
                lastSeen: Int64(c.lastSeen.timeIntervalSince1970), bytesIn: c.received, bytesOut: c.sent))!
        }
        await m.refresh()
        return m
    }
    func conn(_ id: String, _ path: String, host: String, age: TimeInterval, sent: UInt64 = 0, received: UInt64 = 0, outcome: MonitorOutcome = .allowed)
        -> MonitorConnection
    {
        MonitorConnection(
            id: id, processPath: path, host: host, remoteAddress: "203.0.113.1", outcome: outcome, firstSeen: now.addingTimeInterval(-age - 5),
            lastSeen: now.addingTimeInterval(-age), sent: sent, received: received)
    }
    func testSortByMenuOrdersRowsAndChildren() async {
        let m = await model([
            conn("1", "/bin/zeta", host: "a.example.com", age: 10, received: 100), conn("2", "/bin/alpha", host: "b.example.com", age: 200, received: 900),
            conn("3", "/bin/alpha", host: "c.example.org", age: 100, received: 50, outcome: .denied),
            conn("4", "/bin/mid", host: "d.example.com", age: 5, received: 500, outcome: .denied)
        ])
        XCTAssertEqual(m.rows.map(\.title), ["alpha", "mid", "zeta"], "traffic by default")
        m.sort = .name
        XCTAssertEqual(m.rows.map(\.title), ["alpha", "mid", "zeta"])
        m.sort = .lastActivity
        XCTAssertEqual(m.rows.map(\.title), ["mid", "zeta", "alpha"])
        m.sort = .connections
        XCTAssertEqual(m.rows.first?.title, "alpha")
        m.sort = .denied
        XCTAssertEqual(Set(m.rows.prefix(2).map(\.title)), ["alpha", "mid"])
        m.sort = .traffic
        XCTAssertEqual(m.rows.first?.children?.map(\.title), ["example.com", "example.org"])
    }
    func testConnectionLogIsNewestFirstAndLimitedToTheSelection() async {
        let m = await model([
            conn("1", "/bin/a", host: "a.example.com", age: 300), conn("2", "/bin/b", host: "b.example.com", age: 10),
            conn("3", "/bin/a", host: "c.example.com", age: 100)
        ])
        XCTAssertEqual(m.logEntries().map(\.id), ["2", "3", "1"])
        XCTAssertEqual(m.logEntries(limitTo: ["1", "3"]).map(\.id), ["3", "1"])
        XCTAssertEqual(m.logEntries(limit: 1).map(\.id), ["2"])
    }
    func testTopAppsRecentChartAndTimeRangeMenu() async {
        let m = await model([
            conn("1", "/bin/a", host: "a.example.com", age: 30, received: 50), conn("2", "/bin/b", host: "b.example.com", age: 60, received: 500),
            conn("3", "/bin/c", host: "c.example.com", age: 4000, received: 99_999)
        ])
        XCTAssertEqual(m.topApps(now: now).map(\.title), ["b", "a"], "only the last five minutes, by traffic")
        XCTAssertFalse(m.feed.recent.isEmpty, "five-minute series for the Control Center chart")
        m.range = .hour
        XCTAssertEqual(m.records.count, 2, "the 4000 second old connection is outside the last hour")
    }
    func testSortAndLogSettingsPersistAndOldFilesStillLoad() throws {
        var s = AppSettings()
        s.monitor.sort = .denied
        s.monitor.showLog = false
        let e = JSONEncoder()
        let d = JSONDecoder()
        XCTAssertEqual(try d.decode(AppSettings.self, from: e.encode(s)).monitor.sort, .denied)
        // A file written before sort and showLog existed.
        var json = try JSONSerialization.jsonObject(with: e.encode(AppSettings())) as! [String: Any]
        var monitor = json["monitor"] as! [String: Any]
        monitor.removeValue(forKey: "sort")
        monitor.removeValue(forKey: "showLog")
        json["monitor"] = monitor
        let old = try d.decode(AppSettings.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(old.monitor.sort, .traffic)
        XCTAssertTrue(old.monitor.showLog)
    }
}
