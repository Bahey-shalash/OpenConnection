import Foundation
import Testing
@testable import OpenConnectionKit

/// The monitor's log: its days and the domains it counts.
@Suite(.publicSuffixList)
@MainActor struct MonitorLogTests {
    private func c(_ id: String, host: String? = "a.example.com", at offset: TimeInterval = 0) -> MonitorConnection {
        MonitorFakes.connection(id, host: host, at: offset)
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
