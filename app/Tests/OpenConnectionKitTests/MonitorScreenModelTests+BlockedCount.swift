import Foundation
import PolicyService
import PolicyWire
import PortsTestSupport
import Testing
@testable import OpenConnectionKit

/// The dashboard's "Blocked / 24h" count.
extension MonitorScreenModelTests {
    private var blockedCountNow: Date { Date(timeIntervalSince1970: 1_800_000_000) }
    private func refreshed(range: MonitorRange) async throws -> MonitorScreenModel {
        let ts = Int64(blockedCountNow.timeIntervalSince1970)
        let traffic = WindowedTraffic()
        traffic.base.rows = [
            try FakeTraffic.row(
                "recent", process: "/bin/a", host: "ads.example.net", domain: "example.net", outcome: .denied, rule: "bl-1", lastSeen: ts - 100),
            try FakeTraffic.row(
                "hours", process: "/bin/b", host: "t.example.net", domain: "example.net", outcome: .denied, rule: "bl-1", lastSeen: ts - 5 * 3_600)
        ]
        let model = MonitorScreenModel()
        model.feed.trafficSource = traffic
        model.feed.clock = ManualClock(now: blockedCountNow)
        var prefs = AppSettings.Monitor()
        prefs.range = range
        model.feed.readPreferences = { prefs }
        model.writePreferences = { prefs = $0 }
        model.feed.listedRules = { ListedRules(counts: ["list": 1]) { $0.intersection(["bl-1"]) } }
        await model.refresh()
        return model
    }

    /// Pins invariants.md K15: with the range at 24 hours or more the count is the blocklist denials of the last 24 hours.
    @Test("the count is the blocklist denials of the last day when the range covers it")
    func countIsTheBlocklistDenialsOfTheLastDayWhenTheRangeCoversIt() async throws {
        let model = try await refreshed(range: .day)
        #expect(model.feed.daily.blocked == 2)
    }

    /// Pins invariants.md K15 (BUG-MDL-02): a short monitor range should not shrink the 24-hour count.
    @Test("the count does not depend on the monitor range")
    func countDoesNotDependOnTheMonitorRange() async throws {
        let model = try await refreshed(range: .hour)
        #expect(model.records.count == 1, "the hour range lists only the recent denial")
        #expect(model.feed.daily.blocked == 2, "a denial 5 hours ago is still inside the last 24 hours")
    }

    /// BUG-MDL-02: the count is not cut by the row limit of the list either. 1,500 blocklist denials, a list limited to 1,000.
    @Test("the count is not cut by the row limit of the list")
    func countIsNotCutByTheRowLimitOfTheList() async throws {
        let ts = Int64(blockedCountNow.timeIntervalSince1970)
        let traffic = PagedTraffic()
        traffic.rows = try (0..<1_500).map {
            try FakeTraffic.row(
                "d\($0)", process: "/bin/a", host: "ads.example.net", domain: "example.net", outcome: .denied, rule: "bl-1", lastSeen: ts - Int64($0))
        }
        let model = MonitorScreenModel()
        model.feed.trafficSource = traffic
        model.feed.clock = ManualClock(now: blockedCountNow)
        model.feed.listedRules = { ListedRules(counts: ["list": 1]) { $0.intersection(["bl-1"]) } }
        await model.refresh()
        #expect(model.feed.connections.count == 1_000, "the list is limited")
        #expect(model.feed.daily.blocked == 1_500)
    }

    /// On a busy day the blocked connections are not among the newest thousand, and the pages said "Nothing was blocked" beside "205 blocked".
    @Test("a blocked connection is listed however many allowed ones came after it, once for each app and place")
    func aBlockedConnectionIsListedBehindManyAllowedOnes() async throws {
        let ts = Int64(blockedCountNow.timeIntervalSince1970)
        let traffic = PagedTraffic()
        traffic.rows =
            try (0..<1_200).map {
                try FakeTraffic.row("a\($0)", process: "/bin/a", host: "ok.example.net", domain: "example.net", lastSeen: ts - Int64($0))
            }
            + (0..<3).map {
                try FakeTraffic.row(
                    "d\($0)", process: "/bin/a", host: "ads.example.net", domain: "example.net", outcome: .denied, lastSeen: ts - 7_200 - Int64($0))
            }
        let model = MonitorScreenModel()
        model.feed.trafficSource = traffic
        model.feed.clock = ManualClock(now: blockedCountNow)
        model.feed.listedRules = { ListedRules(counts: ["list": 1]) { $0.intersection(["bl-1"]) } }
        await model.refresh()
        #expect(!model.feed.connections.contains { $0.outcome == .denied })
        #expect(model.feed.denials.map(\.id) == ["d0"])
    }

    @Test("an app that tries one blocked place all day does not push the others out of Blocked Lately", arguments: [true, false])
    func oneBusyPlaceDoesNotHideTheOthers(hasList: Bool) async throws {
        let ts = Int64(blockedCountNow.timeIntervalSince1970)
        let traffic = PagedTraffic()
        traffic.rows = try (0..<1_200).map {
            try FakeTraffic.row("d\($0)", process: "/bin/a", host: "ads.example.net", domain: nil, outcome: .denied, lastSeen: ts - Int64($0))
        }
        traffic.rows.append(try FakeTraffic.row("other", process: "/bin/b", host: "t.example.org", domain: nil, outcome: .denied, lastSeen: ts - 7_200))
        traffic.base.seriesDenied = traffic.rows.count
        let model = MonitorScreenModel()
        model.feed.trafficSource = traffic
        model.feed.clock = ManualClock(now: blockedCountNow)
        if hasList { model.feed.listedRules = { ListedRules(counts: ["list": 1]) { $0.intersection(["bl-1"]) } } }
        await model.refresh()
        #expect(model.feed.denials.map(\.id) == ["d0", "other"])
    }

    @Test("the poll asks for the day's denials again after a new one or a minute, and not every time")
    func pollAsksForTheDaysDenialsOnlyAfterANewOne() async throws {
        let ts = Int64(blockedCountNow.timeIntervalSince1970)
        func denial(_ id: String, _ time: Int64) throws -> TrafficConnectionRow {
            try FakeTraffic.row(id, process: "/bin/a", host: "ads.example.net", domain: "example.net", outcome: .denied, rule: "bl-1", lastSeen: time)
        }
        let traffic = PagedTraffic()
        traffic.rows = [try denial("a", ts - 10)]
        let clock = ManualClock(now: blockedCountNow)
        let model = MonitorScreenModel(clock: clock)
        model.feed.trafficSource = traffic
        model.feed.listedRules = { ListedRules(counts: ["list": 1]) { $0.intersection(["bl-1"]) } }
        model.feed.watch()
        func poll() async {
            clock.advance(by: 5)
            await model.refresh(background: true)
        }
        await poll()
        #expect(traffic.denialRequests == 1 && model.feed.daily.blocked == 1)
        await poll()
        #expect(traffic.denialRequests == 1, "nothing new was denied")
        traffic.rows.insert(try denial("b", ts + 9), at: 0)
        await poll()
        #expect(traffic.denialRequests == 2 && model.feed.daily.blocked == 2)
        clock.advance(by: 60)
        await poll()
        #expect(traffic.denialRequests == 3, "old ones may have left the day")
        await model.refresh()
        #expect(traffic.denialRequests == 4, "asked for by hand")
    }
}
