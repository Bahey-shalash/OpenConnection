import PortsTestSupport
import XCTest
import TrafficStats
import ConnectionHistory
import PolicyWire
@testable import OpenConnectionKit

@MainActor final class MonitorModelTests: XCTestCase {
    override func setUp() async throws { RegistrableDomain.use(PublicSuffixList.bundled) }
    override func tearDown() async throws { RegistrableDomain.use(nil) }
    let uid: UInt32 = 501
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func seed() async throws -> (ConnectionHistoryStore, [String]) {
        let store = try ConnectionHistoryStore(limits: HistoryLimits(closedDetailRetentionSeconds: 200_000))
        var ids: [String] = []
        func open(
            _ app: String, host: String?, addr: String, verdict: HistoricalVerdict, rule: String? = nil, sent: UInt64, received: UInt64, incoming: Bool = false,
            age: TimeInterval = 60
        ) async throws {
            let id = UUID().uuidString
            ids.append(id)
            try await store.open(
                ConnectionDescriptor(
                    flowID: id, userID: uid, processInstanceID: app, executablePath: app, remoteAddress: addr, remotePort: 443,
                    verifiedHostnames: host.map { [$0] } ?? [], direction: incoming ? .incoming : .outgoing, startedAt: now.addingTimeInterval(-age),
                    historicalVerdict: verdict, historicalRuleID: rule), now: now)
            if verdict == .allowed {
                try await store.observe(
                    flowID: id, userID: uid, TrafficObservation(sequence: 1, observedAt: now.addingTimeInterval(-age + 10), sent: sent, received: received),
                    now: now)
            }
        }
        try await open(
            "/Applications/A.app/Contents/MacOS/A", host: "api.example.com", addr: "203.0.113.1", verdict: .allowed, rule: "rule-1", sent: 100, received: 1000)
        try await open("/Applications/A.app/Contents/MacOS/A", host: "cdn.example.com", addr: "203.0.113.2", verdict: .allowed, sent: 50, received: 5000)
        try await open("/usr/bin/curl", host: "tracker.example.net", addr: "203.0.113.3", verdict: .denied, rule: "rule-2", sent: 0, received: 0)
        try await open("/usr/bin/curl", host: nil, addr: "198.51.100.9", verdict: .allowed, sent: 10, received: 20, incoming: true)
        try await open("/usr/bin/old", host: "old.example.com", addr: "203.0.113.4", verdict: .allowed, sent: 1, received: 1, age: 90_000)
        return (store, ids)
    }
    private func model(_ store: ConnectionHistoryStore) async -> MonitorModel {
        let m = MonitorModel()
        m.source = StoreHistorySource(store: store, uid: uid, clock: ManualClock(now: now))
        m.clock = ManualClock(now: self.now)
        var prefs = AppSettings.Monitor()
        prefs.range = .day
        m.readPreferences = { prefs }
        m.writePreferences = { prefs = $0 }
        await m.refresh()
        return m
    }
    func testGroupingByProcessDomainAndHost() async throws {
        let (store, _) = try await seed()
        let m = await model(store)
        XCTAssertEqual(m.records.count, 4, "the 25-hour-old record is outside the range")
        let byProcess = m.rows
        XCTAssertEqual(
            byProcess.map(\.title),
            ["A", "curl"].sorted { a, b in (byProcess.first { $0.title == a }?.total ?? 0) > (byProcess.first { $0.title == b }?.total ?? 0) })
        let a = try XCTUnwrap(byProcess.first { $0.title == "A" })
        XCTAssertEqual(a.sent, 150)
        XCTAssertEqual(a.received, 6000)
        XCTAssertEqual(a.connections, 2)
        XCTAssertEqual(a.children?.map(\.title), ["example.com"])
        let curl = try XCTUnwrap(byProcess.first { $0.title == "curl" })
        XCTAssertEqual(curl.denied, 1)
        XCTAssertEqual(curl.allowed, 1)
        XCTAssertTrue(Set(curl.children?.map(\.title) ?? []).isSuperset(of: ["example.net", "198.51.100.9"]))
        m.hierarchy = .domain
        XCTAssertEqual(Set(m.rows.map(\.title)), ["example.com", "example.net", "198.51.100.9"])
        m.hierarchy = .host
        XCTAssertTrue(Set(m.rows.map(\.title)).contains("api.example.com"))
        XCTAssertEqual(m.rows.first { $0.title == "198.51.100.9" }?.level, .address)
    }
    func testFiltersSearchRangeAndTotals() async throws {
        let (store, _) = try await seed()
        let m = await model(store)
        m.filter = .denied
        XCTAssertEqual(m.records.count, 1)
        XCTAssertEqual(m.totals.denied, 1)
        m.filter = .incoming
        XCTAssertEqual(m.records.count, 1)
        m.filter = .allowed
        XCTAssertEqual(m.records.count, 3)
        m.filter = .all
        m.search = "TRACKER"
        XCTAssertEqual(m.records.count, 1)
        m.search = ""
        XCTAssertEqual(m.totals.sent, 160)
        XCTAssertEqual(m.totals.received, 6020)
        m.range = .all
        XCTAssertEqual(m.records.count, 5)
        m.range = .fiveMinutes
        XCTAssertEqual(m.records.count, 4)
    }
    func testPreferencesAreSharedWithSettings() async throws {
        let (store, _) = try await seed()
        let m = await model(store)
        m.hierarchy = .host
        XCTAssertEqual(m.readPreferences().hierarchy, .host)
        m.includeLocalNetwork = false
        XCTAssertFalse(m.readPreferences().includeLocalNetwork)
    }
    func testHideRemovesDetailsButKeepsAggregates() async throws {
        let (store, _) = try await seed()
        let m = await model(store)
        let before = m.totals
        let row = try XCTUnwrap(m.rows.first { $0.title == "A" })
        await m.hide(row)
        XCTAssertEqual(m.hiddenConnections, 2)
        XCTAssertEqual(m.records.count, 2)
        XCTAssertEqual(m.hiddenTraffic.received, 6000)
        XCTAssertNil(m.rows.first { $0.title == "A" })
        XCTAssertEqual(before.received, 6020)
        XCTAssertNil(m.pendingHide)
    }
    func testRefreshReportsHistoricalRuleUse() async throws {
        let (store, _) = try await seed()
        let m = MonitorModel()
        m.source = StoreHistorySource(store: store, uid: uid, clock: ManualClock(now: now))
        var used: [String: Date] = [:]
        m.onRuleUse = { used = $0 }
        await m.refresh()
        XCTAssertEqual(Set(used.keys), ["rule-1", "rule-2"])
    }
    func testOtherUsersHistoryIsNotReadable() async throws {
        let (store, _) = try await seed()
        let m = MonitorModel()
        m.source = StoreHistorySource(store: store, uid: 777, clock: ManualClock(now: now))
        await m.refresh()
        XCTAssertEqual(m.connections.count, 0)
        XCTAssertTrue(m.hasData)
    }
    func testChartFollowsRange() async throws {
        let (store, _) = try await seed()
        let m = await model(store)
        XCTAssertFalse(m.chart.isEmpty)
        XCTAssertEqual(ByteFormat.string(1500), "1.5 KB")
        XCTAssertEqual(ByteFormat.string(10, bits: true), "80 b")
    }
    func testWithoutSourceReportsStatus() async {
        let m = MonitorModel()
        await m.refresh()
        XCTAssertFalse(m.hasData)
        XCTAssertTrue(m.rows.isEmpty)
        XCTAssertTrue(m.status.contains("Not connected"))
    }
}
