import XCTest
import PolicyWire
@testable import OpenConnectionKit

/// The monitor's time ranges up to all time (history-store-design.md, section 5) and the model API of the two history calls.
@MainActor final class MonitorRangeAndHistoryCallsTests: XCTestCase {
    private func decode(_ json: String) throws -> AppSettings { try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8)) }

    func testTheRangesKeepTheirTextAndAllKeepsItsRawValue() throws {
        XCTAssertEqual(
            MonitorRange.allCases.map(\.rawValue), ["fiveMinutes", "hour", "day", "week", "month", "year", "all"],
            "the order is the order of the menu, shortest first")
        XCTAssertEqual(MonitorRange.all.rawValue, "all")
        XCTAssertEqual(MonitorRange.all.title, "All time")
        XCTAssertEqual(
            MonitorRange.allCases.map(\.title), ["Last 5 minutes", "Last hour", "Last 24 hours", "Last 7 days", "Last 30 days", "Last year", "All time"])
        XCTAssertEqual(MonitorRange.allCases.map(\.seconds), [300, 3_600, 86_400, 604_800, 2_592_000, 31_536_000, nil])
    }

    func testEachRangeIsStoredUnderItsRawValueAndReadBack() throws {
        for range in MonitorRange.allCases {
            var settings = AppSettings()
            settings.monitor.range = range
            let json = try String(decoding: JSONEncoder().encode(settings), as: UTF8.self)
            XCTAssertTrue(json.contains("\"range\":\"\(range.rawValue)\""), json)
            XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8)).monitor.range, range)
        }
    }

    /// An older build must not lose its settings over a range a newer build wrote, and a newer build over a damaged one.
    func testARangeThatIsNotKnownMeansTheLastHour() throws {
        for value in [#""decade""#, #""""#, #""Hour""#, "3", "null", "true", "[]", "{}"] {
            let settings = try decode(#"{"monitor":{"range":\#(value),"refreshSeconds":9}}"#)
            XCTAssertEqual(settings.monitor.range, .hour, value)
            XCTAssertEqual(settings.monitor.refreshSeconds, 9, "the rest of the section still decodes: \(value)")
        }
        XCTAssertEqual(try decode(#"{"monitor":{"range":"year"}}"#).monitor.range, .year)
        XCTAssertEqual(try decode(#"{"monitor":{}}"#).monitor.range, .hour)
        XCTAssertEqual(try JSONDecoder().decode([MonitorRange].self, from: Data(#"["week","later"]"#.utf8)), [.week, .hour])
    }

    func testTheSeriesOfEachRangeHasAboutAHundredPointsOrSo() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let table: [(MonitorRange, Int64, Int64)] = [
            (.fiveMinutes, 300, 10), (.hour, 3_600, 60), (.day, 86_400, 600), (.week, 604_800, 3_600), (.month, 2_592_000, 21_600),
            (.year, 31_536_000, 259_200), (.all, 315_360_000, 2_592_000)
        ]
        for (range, span, step) in table {
            let q = MonitorAggregator.seriesQuery(range: range, now: now)
            XCTAssertEqual(q.to, 1_800_000_000, "\(range)")
            XCTAssertEqual(q.to - q.from, span, "\(range)")
            XCTAssertEqual(q.step, step, "\(range)")
            XCTAssertEqual(q.dimension, .all)
            XCTAssertTrue((30...200).contains(span / step), "\(range): \(span / step) points")
        }
    }

    func testTheMapWindowOfEachRange() {
        let table: [(MonitorRange, Int64)] = [
            (.fiveMinutes, 300), (.hour, 3_600), (.day, 86_400), (.week, 604_800), (.month, 2_592_000), (.year, 31_536_000),
            (.all, TrafficWindow.maximumSeconds)
        ]
        for (range, seconds) in table { XCTAssertEqual(GeoMapModel.windowSeconds(for: range), seconds, "\(range)") }
    }

    func testTheLegacyChartReadsTheDayTierForEveryRangeFromADay() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshot = Self.snapshot(now: now)
        XCTAssertEqual(MonitorAggregator.chart(snapshot, range: .hour, now: now).count, 1)
        for range in [MonitorRange.day, .week, .month, .year, .all] {
            XCTAssertEqual(MonitorAggregator.chart(snapshot, range: range, now: now).map(\.sent), [7], "\(range)")
        }
    }

    private static func snapshot(now: Date) -> UserHistorySnapshot {
        func bucket(_ tier: String, sent: UInt64) -> [String: Any] {
            ["tierID": tier, "start": ISO8601DateFormatter().string(from: now.addingTimeInterval(-60)), "traffic": ["sent": sent, "received": 0]]
        }
        let zero: [String: Any] = ["sent": 0, "received": 0]
        let object: [String: Any] = [
            "userID": 501, "totalTraffic": zero, "hiddenTraffic": zero, "connectionsOpened": 0, "hiddenConnections": 0, "connections": [] as [Any],
            "timeline": [bucket("hour", sent: 3), bucket("day", sent: 7)], "hiddenTimeline": [] as [Any]
        ]
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try! decoder.decode(UserHistorySnapshot.self, from: JSONSerialization.data(withJSONObject: object))
    }

    // MARK: the two calls

    func testTheDestinationListIsASourceCallThatSourcesWithoutItRefuse() async throws {
        let source: any TrafficSource = DemoTrafficSource()
        do {
            _ = try await source.destinations(TrafficDestinationsQuery())
            XCTFail("a source without the list answered")
        } catch { XCTAssertTrue(error is StoreError) }
    }

    func testTheStoreErasesTheServicesHistoryThroughItsBackend() async throws {
        let backend = FakeBackend()
        await backend.setPush(false)
        let store = makeStore()
        await store.attach(backend)
        let kept = await store.mirror.eraseHistory()
        XCTAssertEqual(kept?.connections, 4)
        XCTAssertEqual(kept?.ruleUsage, 0)
        let everything = await store.mirror.eraseHistory(includeRuleUsage: true)
        XCTAssertEqual(everything?.ruleUsage, 2)
        let asked = await backend.erases
        XCTAssertEqual(asked, [false, true])
        XCTAssertNil(store.syncMessage)
        await backend.refuseErase("unauthorized")
        let refused = await store.mirror.eraseHistory()
        XCTAssertNil(refused)
        XCTAssertNotNil(store.syncMessage, "a refusal is shown, not swallowed")
        let local = makeStore()
        let none = await local.mirror.eraseHistory()
        XCTAssertNil(none, "without a service there is nothing to erase")
    }

    func testABackendWithoutTheCallRefuses() async throws {
        do {
            _ = try await NoCallsBackend().eraseHistory(includeRuleUsage: false)
            XCTFail("a backend without the call erased")
        } catch { XCTAssertTrue(error is StoreError) }
    }
}

/// A backend that offers only what every service has.
private struct NoCallsBackend: ConfigurationBackend {
    func revisions() async throws -> ConfigurationRevisions { throw StoreError.invalid("none") }
    func snapshot(includeBlocklistRules: Bool) async throws -> ConfigurationSnapshot { throw StoreError.invalid("none") }
    func apply(_ change: ConfigurationChange) async throws -> ConfigurationChangeResult { throw StoreError.invalid("none") }
    func settingsSnapshot() async throws -> SettingsSnapshot { throw StoreError.invalid("none") }
    func pushSettings(_ change: SettingsChange) async throws -> ConfigurationRevisions { throw StoreError.invalid("none") }
    func ruleUsage() async throws -> [RuleUsageEntry] { [] }
}
