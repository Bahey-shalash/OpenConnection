import Foundation
import PolicyWire
import PortsTestSupport
import Testing
import TrafficStats

@testable import OpenConnectionKit

/// How the Monitor lists what it knows: the sort menu, the connection log, the top programs and the range menu.
extension MonitorScreenModelTests {
    private var now: Date { Date(timeIntervalSince1970: 1_800_000_000) }

    private func model(_ conns: [MonitorConnection]) async -> MonitorScreenModel {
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

    private func conn(
        _ id: String, _ path: String, host: String, age: TimeInterval, sent: UInt64 = 0, received: UInt64 = 0, outcome: MonitorOutcome = .allowed
    ) -> MonitorConnection {
        MonitorConnection(
            id: id, processPath: path, host: host, remoteAddress: "203.0.113.1", outcome: outcome, firstSeen: now.addingTimeInterval(-age - 5),
            lastSeen: now.addingTimeInterval(-age), sent: sent, received: received)
    }

    @Test("the sort menu orders the rows and their children", .publicSuffixList)
    func sortMenuOrdersTheRowsAndTheirChildren() async {
        let m = await model([
            conn("1", "/bin/zeta", host: "a.example.com", age: 10, received: 100), conn("2", "/bin/alpha", host: "b.example.com", age: 200, received: 900),
            conn("3", "/bin/alpha", host: "c.example.org", age: 100, received: 50, outcome: .denied),
            conn("4", "/bin/mid", host: "d.example.com", age: 5, received: 500, outcome: .denied)
        ])
        #expect(m.rows.map(\.title) == ["alpha", "mid", "zeta"], "traffic by default")
        m.sort = .name
        #expect(m.rows.map(\.title) == ["alpha", "mid", "zeta"])
        m.sort = .lastActivity
        #expect(m.rows.map(\.title) == ["mid", "zeta", "alpha"])
        m.sort = .connections
        #expect(m.rows.first?.title == "alpha")
        m.sort = .denied
        #expect(Set(m.rows.prefix(2).map(\.title)) == ["alpha", "mid"])
        m.sort = .traffic
        #expect(m.rows.first?.children?.map(\.title) == ["example.com", "example.org"])
    }

    @Test("the connection log is newest first and limited to the selection", .publicSuffixList)
    func connectionLogIsNewestFirstAndLimitedToTheSelection() async {
        let m = await model([
            conn("1", "/bin/a", host: "a.example.com", age: 300), conn("2", "/bin/b", host: "b.example.com", age: 10),
            conn("3", "/bin/a", host: "c.example.com", age: 100)
        ])
        #expect(m.logEntries().map(\.id) == ["2", "3", "1"])
        #expect(m.logEntries(limitTo: ["1", "3"]).map(\.id) == ["3", "1"])
        #expect(m.logEntries(limit: 1).map(\.id) == ["2"])
    }

    @Test("a log that does not show every connection says that these are the newest", .publicSuffixList, .shippedCatalogue())
    func aCutLogSaysSo() async {
        let m = await model((0..<4).map { conn("\($0)", $0 == 0 ? "/bin/b" : "/bin/a", host: "a.example.com", age: Double($0)) })
        // The chart of a longer range would hold traffic that no connection is kept of.
        m.range = .day
        await m.refresh()
        #expect(m.logSubtitle(of: m.logEntries()) == "4 connections to 1 site")
        #expect(m.logSubtitle(of: m.logEntries(limit: 3)) == "The newest 3 connections, to 1 site")
        #expect(m.logSubtitle(of: m.logEntries(limitTo: ["0"], limit: 3), limitTo: ["0"]) == "1 connection to 1 site")
    }

    @Test("the menu bar panel knows an app's connections whatever the Map is narrowed to", .publicSuffixList)
    func thePanelDoesNotFollowTheMapsFilter() async throws {
        let m = await model([conn("1", "/bin/a", host: "a.example.com", age: 30), conn("2", "/bin/b", host: "b.example.com", age: 60)])
        m.filter = .denied
        m.search = "nothing like this"
        let row = try #require(m.topApps(now: now).first { $0.title == "a" })
        #expect(m.records(for: row).isEmpty)
        #expect(row.program == "/bin/a" && m.recentConnections(of: row).map(\.id) == ["1"])
    }

    @Test("the top programs, the recent chart and the time range menu", .publicSuffixList)
    func topProgramsTheRecentChartAndTheTimeRangeMenu() async {
        let m = await model([
            conn("1", "/bin/a", host: "a.example.com", age: 30, received: 50), conn("2", "/bin/b", host: "b.example.com", age: 60, received: 500),
            conn("3", "/bin/c", host: "c.example.com", age: 4000, received: 99_999)
        ])
        #expect(m.topApps(now: now).map(\.title) == ["b", "a"], "only the last five minutes, by traffic")
        #expect(!m.feed.recent.isEmpty, "five-minute series for the Control Center chart")
        m.range = .hour
        #expect(m.records.count == 2, "the 4000 second old connection is outside the last hour")
    }
}
