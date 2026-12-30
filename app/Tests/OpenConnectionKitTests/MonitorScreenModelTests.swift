import PortsTestSupport
import PolicyCore
import PolicyService
import AgentClient
import TrafficStats
@testable import OpenConnectionKit
import PolicyWire
import Foundation
import Testing

/// The Monitor's screen model with a fake traffic source: the user scope, the statistics problems and the daily figures.
@MainActor struct MonitorScreenModelTests {
    @Test("the monitor asks for other users only when the scope says so")
    func asksForOtherUsersOnlyWhenTheScopeSaysSo() async throws {
        let t = FakeTraffic()
        let m = MonitorScreenModel()
        m.feed.trafficSource = t
        m.feed.clock = ManualClock()
        var prefs = AppSettings.Monitor()
        prefs.range = .all
        m.feed.readPreferences = { prefs }
        m.writePreferences = { prefs = $0 }
        await m.refresh()
        #expect(t.lastQuery?.includeOtherUsers == nil)
        m.userScope = .all
        await m.refresh()
        #expect(t.lastQuery?.includeOtherUsers == true)
        #expect(m.feed.status.contains("all users"))
        t.rows = [
            try FakeBackend.decode([
                "connectionID": "1", "process": "/bin/a", "remotePort": 443, "outcome": "allowed", "firstSeen": 1, "lastSeen": 1_800_000_000, "bytesIn": 1,
                "bytesOut": 1, "userID": 502, "remoteAddress": "203.0.113.1"
            ])
        ]
        await m.refresh()
        #expect(m.feed.connections.first?.userID == 502)
    }

    @Test("a statistics problem is shown as a problem, not just an error")
    func statisticsProblemsAreShownAsProblemsNotJustErrors() async {
        let t = FakeTraffic()
        t.failure = AgentClientError.service(.invalid("statistics-rollback-detected"))
        let m = MonitorScreenModel()
        m.feed.trafficSource = t
        await m.refresh()
        #expect(m.feed.statisticsProblem?.contains("rollback") == true)
        #expect(!m.feed.hasData)
        t.failure = nil
        await m.refresh()
        #expect(m.feed.statisticsProblem == nil, "it clears when statistics work again")
    }

    @Test("the daily summary counts only the blocklist denials of the last 24 hours")
    @MainActor func dailySummaryCountsOnlyBlocklistDenialsOfTheLastDay() async throws {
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
        m.feed.listedRules = { ListedRules(counts: ["list": 1]) { $0.intersection(["bl-1"]) } }
        t.rows = [
            try FakeTraffic.row("a", process: "/bin/a", host: "ads.example.net", domain: "example.net", outcome: .denied, rule: "bl-1", lastSeen: ts - 100),
            try FakeTraffic.row("b", process: "/bin/b", host: "x.example.net", domain: "example.net", outcome: .denied, rule: "user-rule", lastSeen: ts - 100),
            try FakeTraffic.row("c", process: "/bin/c", host: "old.example.net", domain: "example.net", outcome: .denied, rule: "bl-1", lastSeen: ts - 200_000)
        ]
        await m.refresh()
        #expect(m.feed.daily.blocked == 1, "only the blocklist denial of the last 24 hours")
        #expect(m.feed.daily.sent == 120)
        #expect(m.feed.daily.received == 1200)
    }
}
