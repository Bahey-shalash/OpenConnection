import Foundation
import Testing
@testable import OpenConnectionKit

/// The monitor's time ranges up to all time (history-store-design.md, section 5) and how a range is stored.
struct MonitorRangeTests {
    private func decode(_ json: String) throws -> AppSettings { try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8)) }

    @Test("the ranges keep their text and all keeps its raw value")
    func rangesKeepTheirTextAndAllKeepsItsRawValue() {
        #expect(
            MonitorRange.allCases.map(\.rawValue) == ["fiveMinutes", "hour", "day", "week", "month", "year", "all"],
            "the order is the order of the menu, shortest first")
        #expect(MonitorRange.all.rawValue == "all")
        #expect(MonitorRange.all.title == "All time")
        #expect(
            MonitorRange.allCases.map(\.title) == ["Last 5 minutes", "Last hour", "Last 24 hours", "Last 7 days", "Last 30 days", "Last year", "All time"])
        #expect(MonitorRange.allCases.map(\.seconds) == [300, 3_600, 86_400, 604_800, 2_592_000, 31_536_000, nil])
    }

    @Test("each range is stored under its raw value and read back", arguments: MonitorRange.allCases)
    func eachRangeIsStoredUnderItsRawValueAndReadBack(range: MonitorRange) throws {
        var settings = AppSettings()
        settings.monitor.range = range
        let json = try String(decoding: JSONEncoder().encode(settings), as: UTF8.self)
        #expect(json.contains("\"range\":\"\(range.rawValue)\""), "\(json)")
        #expect(try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8)).monitor.range == range)
    }

    /// An older build must not lose its settings over a range a newer build wrote, and a newer build over a damaged one.
    @Test("a range that is not known means the last hour", arguments: [#""decade""#, #""""#, #""Hour""#, "3", "null", "true", "[]", "{}"])
    func rangeThatIsNotKnownMeansTheLastHour(value: String) throws {
        let settings = try decode(#"{"monitor":{"range":\#(value),"refreshSeconds":9}}"#)
        #expect(settings.monitor.range == .hour, "\(value)")
        #expect(settings.monitor.refreshSeconds == 9, "the rest of the section still decodes: \(value)")
    }

    @Test("a known range is kept and a missing or listed unknown one is the last hour")
    func knownRangeIsKeptAndAMissingOrListedUnknownOneIsTheLastHour() throws {
        #expect(try decode(#"{"monitor":{"range":"year"}}"#).monitor.range == .year)
        #expect(try decode(#"{"monitor":{}}"#).monitor.range == .hour)
        #expect(try JSONDecoder().decode([MonitorRange].self, from: Data(#"["week","later"]"#.utf8)) == [.week, .hour])
    }
}
