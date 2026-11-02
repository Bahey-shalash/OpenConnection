import Foundation
import PolicyWire
import PortsTestSupport
import Testing
import TrafficStats
@testable import OpenConnectionKit

/// The Monitor's rows, filters, totals and hiding, read from a history snapshot of the viewer's own connections.
extension MonitorScreenModelTests {
    private var viewer: UInt32 { 501 }
    private var historyNow: Date { Date(timeIntervalSince1970: 1_800_000_000) }

    private func seed() -> (HistorySnapshotBuilder, [String]) {
        let uid = viewer
        let now = historyNow
        var history = HistorySnapshotBuilder(userID: uid)
        var ids: [String] = []
        func open(
            _ app: String, host: String?, addr: String, verdict: HistoricalVerdict, rule: String? = nil, sent: UInt64, received: UInt64, incoming: Bool = false,
            age: TimeInterval = 60
        ) {
            let id = UUID().uuidString
            ids.append(id)
            let reports =
                verdict == .allowed
                ? [TrafficObservation(sequence: 1, observedAt: now.addingTimeInterval(-age + 10), sent: sent, received: received)] : []
            history.add(
                ConnectionDescriptor(
                    flowID: id, userID: uid, processInstanceID: app, executablePath: app, remoteAddress: addr, remotePort: 443,
                    verifiedHostnames: host.map { [$0] } ?? [], direction: incoming ? .incoming : .outgoing, startedAt: now.addingTimeInterval(-age),
                    historicalVerdict: verdict, historicalRuleID: rule), reports: reports)
        }
        open("/Applications/A.app/Contents/MacOS/A", host: "api.example.com", addr: "203.0.113.1", verdict: .allowed, rule: "rule-1", sent: 100, received: 1000)
        open("/Applications/A.app/Contents/MacOS/A", host: "cdn.example.com", addr: "203.0.113.2", verdict: .allowed, sent: 50, received: 5000)
        open("/usr/bin/curl", host: "tracker.example.net", addr: "203.0.113.3", verdict: .denied, rule: "rule-2", sent: 0, received: 0)
        open("/usr/bin/curl", host: nil, addr: "198.51.100.9", verdict: .allowed, sent: 10, received: 20, incoming: true)
        open("/usr/bin/old", host: "old.example.com", addr: "203.0.113.4", verdict: .allowed, sent: 1, received: 1, age: 90_000)
        return (history, ids)
    }
    private func historySource(_ history: HistorySnapshotBuilder, viewer other: UInt32? = nil) -> SnapshotHistorySource {
        SnapshotHistorySource(snapshot: history.snapshot(now: historyNow), viewer: other ?? viewer)
    }
    private func historyModel(_ store: HistorySnapshotBuilder) async -> MonitorScreenModel {
        let m = MonitorScreenModel()
        m.feed.source = historySource(store)
        m.feed.clock = ManualClock(now: historyNow)
        var prefs = AppSettings.Monitor()
        prefs.range = .day
        m.feed.readPreferences = { prefs }
        m.writePreferences = { prefs = $0 }
        await m.refresh()
        return m
    }

    @Test("rows group by process, domain and host", .publicSuffixList)
    func rowsGroupByProcessDomainAndHost() async throws {
        let (store, _) = seed()
        let m = await historyModel(store)
        #expect(m.records.count == 4, "the 25-hour-old record is outside the range")
        let byProcess = m.rows
        #expect(
            byProcess.map(\.title)
                == ["A", "curl"].sorted { a, b in (byProcess.first { $0.title == a }?.total ?? 0) > (byProcess.first { $0.title == b }?.total ?? 0) })
        let a = try #require(byProcess.first { $0.title == "A" })
        #expect(a.sent == 150)
        #expect(a.received == 6000)
        #expect(a.connections == 2)
        #expect(a.children?.map(\.title) == ["example.com"])
        let curl = try #require(byProcess.first { $0.title == "curl" })
        #expect(curl.denied == 1)
        #expect(curl.allowed == 1)
        let curlChildren = Set(curl.children?.map(\.title) ?? [])
        #expect(curlChildren.isSuperset(of: ["example.net", "198.51.100.9"]))
        m.hierarchy = .domain
        #expect(Set(m.rows.map(\.title)) == ["example.com", "example.net", "198.51.100.9"])
        m.hierarchy = .host
        #expect(Set(m.rows.map(\.title)).contains("api.example.com"))
        #expect(m.rows.first { $0.title == "198.51.100.9" }?.level == .address)
    }

    @Test("filters, search, range and totals narrow the records", .publicSuffixList)
    func filtersSearchRangeAndTotalsNarrowTheRecords() async {
        let (store, _) = seed()
        let m = await historyModel(store)
        m.filter = .denied
        #expect(m.records.count == 1)
        #expect(m.totals.denied == 1)
        m.filter = .incoming
        #expect(m.records.count == 1)
        m.filter = .allowed
        #expect(m.records.count == 3)
        m.filter = .all
        m.search = "TRACKER"
        #expect(m.records.count == 1)
        m.search = ""
        #expect(m.totals.sent == 160)
        #expect(m.totals.received == 6020)
        m.range = .all
        #expect(m.records.count == 5)
        m.range = .fiveMinutes
        #expect(m.records.count == 4)
    }

    @Test("preferences are shared with settings", .publicSuffixList)
    func preferencesAreSharedWithSettings() async {
        let (store, _) = seed()
        let m = await historyModel(store)
        m.hierarchy = .host
        #expect(m.feed.readPreferences().hierarchy == .host)
        m.includeLocalNetwork = false
        #expect(!m.feed.readPreferences().includeLocalNetwork)
    }

    @Test("hiding removes the details but keeps the aggregates", .publicSuffixList)
    func hidingRemovesTheDetailsButKeepsTheAggregates() async throws {
        let (store, _) = seed()
        let m = await historyModel(store)
        let before = m.totals
        let row = try #require(m.rows.first { $0.title == "A" })
        await m.hide(row)
        #expect(m.feed.hiddenConnections == 2)
        #expect(m.records.count == 2)
        #expect(m.feed.hiddenTraffic.received == 6000)
        #expect(m.rows.first { $0.title == "A" } == nil)
        #expect(before.received == 6020)
        #expect(m.pendingHide == nil)
    }

    @Test("a refresh reports the historical rule use", .publicSuffixList)
    func refreshReportsTheHistoricalRuleUse() async {
        let (store, _) = seed()
        let m = MonitorScreenModel()
        m.feed.source = historySource(store)
        var used: [String: Date] = [:]
        m.feed.onRuleUse = { used = $0 }
        await m.refresh()
        #expect(Set(used.keys) == ["rule-1", "rule-2"])
    }

    @Test("another user's history is not readable", .publicSuffixList)
    func otherUsersHistoryIsNotReadable() async {
        let (store, _) = seed()
        let m = MonitorScreenModel()
        m.feed.source = historySource(store, viewer: 777)
        await m.refresh()
        #expect(m.feed.connections.count == 0)
        #expect(m.feed.hasData)
    }

    @Test("the chart has points for the range", .publicSuffixList)
    func chartHasPointsForTheRange() async {
        let (store, _) = seed()
        let m = await historyModel(store)
        #expect(!m.feed.chart.isEmpty)
    }

    @Test("without a source the status says not connected")
    func withoutASourceTheStatusSaysNotConnected() async {
        let m = MonitorScreenModel()
        await m.refresh()
        #expect(!m.feed.hasData)
        #expect(m.rows.isEmpty)
        #expect(m.feed.status.contains("Not connected"))
    }
}
