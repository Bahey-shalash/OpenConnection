import Foundation
import Testing
@testable import OpenConnectionKit

/// The monitor's log: its days and the domains it counts.
@Suite(.publicSuffixList)
@MainActor struct MonitorLogTests {
    private func c(_ id: String, host: String? = "a.example.com", at offset: TimeInterval = 0) -> MonitorConnection {
        MonitorFakes.connection(id, host: host, at: offset)
    }

    @Test("copying takes the places of the picked rows, and nothing when none of them is in the list any more")
    func copyingTakesThePickedRowsOfTheList() {
        let entries = [c("1", host: "b.example.com"), c("2", host: "a.example.com"), c("3", host: "b.example.com")]
        #expect(MonitorLogPane.copied(["1", "2", "3"], of: entries) == [entries[0].place, entries[1].place].joined(separator: "\n"))
        #expect(MonitorLogPane.copied(["gone"], of: entries) == nil)
        #expect(MonitorLogPane.copied([], of: entries) == nil)
    }

    @Test("the log groups neighbours by day and counts domains")
    func logGroupsNeighboursByDayAndCountsDomains() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let days = MonitorLog.days([c("1", at: 90_000), c("2", at: 89_000), c("3", at: 0)], calendar: calendar)
        #expect(days.map { $0.items.map(\.id) } == [["1", "2"], ["3"]])
        #expect(MonitorLog.domainCount([c("1"), c("2", host: "b.example.com"), c("3", host: "example.org")]) == 2)
    }

    @Test("today and yesterday have names")
    func todayAndYesterdayHaveNames() {
        #expect(MonitorLog.dayTitle(Date()) == tr("Today"))
        #expect(MonitorLog.dayTitle(Date().addingTimeInterval(-86_400)) == tr("Yesterday"))
        #expect(!MonitorLog.dayTitle(MonitorFakes.t0).isEmpty)
    }
}
