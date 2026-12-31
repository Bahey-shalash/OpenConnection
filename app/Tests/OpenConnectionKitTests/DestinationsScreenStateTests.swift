import Foundation
import Testing
@testable import OpenConnectionKit

/// The History screen's filters, order and statuses, moved out of the view (SRP-ACT-06).
@Suite(.publicSuffixList)
struct DestinationsScreenStateTests {
    private func record(
        _ server: String = "api.example.com", path: String = "/bin/app", country: String? = nil, city: String? = nil
    ) -> DestinationRecord {
        DestinationsScreenFakes.record(server, path: path, country: country, city: city)
    }
    private func status(_ kind: DestinationStatus.Kind) -> DestinationStatus { DestinationsScreenFakes.status(kind) }

    @Test("a status is nil until the first evaluation, then known or unknown")
    func statusIsNilUntilTheFirstEvaluationThenKnownOrUnknown() {
        var state = DestinationsScreenState()
        let r = record()
        #expect(state.status(of: r) == nil)
        state.receive(statuses: [:])
        #expect(state.status(of: r)?.kind == .unknown)
        state.receive(statuses: [r.key: status(.blocked)])
        #expect(state.status(of: r)?.kind == .blocked)
        #expect(state.rows(of: [r]).first?.status?.kind == .blocked)
    }

    @Test("the filter goes by what happened, as the sign of a row does, and the undecided filter keeps unevaluated rows")
    func statusFilterGoesByWhatHappened() {
        var state = DestinationsScreenState()
        state.sortOrder = []
        func row(_ server: String, _ outcome: MonitorOutcome, _ kind: DestinationStatus.Kind?) -> DestinationRow {
            var r = record(server)
            r.lastOutcome = outcome
            return DestinationRow(record: r, status: kind.map(status))
        }
        // The first was let through before its list came. The third was let through once and blocked once.
        let rows = [
            row("a.example.com", .allowed, .blocked), row("b.example.com", .denied, .allowed), row("c.example.com", .unknown, .unknown),
            row("d.example.com", .allowed, nil)
        ]
        func kept() -> [String] { state.visible(rows).map(\.server) }
        #expect(kept().count == 4)
        state.statusFilter = .blocked
        #expect(kept() == ["b.example.com", "c.example.com"])
        state.statusFilter = .allowed
        #expect(kept() == ["a.example.com", "c.example.com", "d.example.com"])
        state.statusFilter = .undecided
        #expect(kept() == ["c.example.com", "d.example.com"])
    }

    @Test("the program filter and the country filter each restrict the rows")
    func programAndCountryFiltersEachRestrictTheRows() {
        var state = DestinationsScreenState()
        var ported = record("a.example.com", path: "/bin/one", country: "DE", city: "Berlin")
        ported.addresses = ["192.0.2.9"]
        let rows = [DestinationRow(record: ported, status: nil), DestinationRow(record: record("b.example.org", path: "/bin/two", country: "FR"), status: nil)]
        state.programFilter = "/bin/one"
        #expect(state.visible(rows).map(\.server) == ["a.example.com"])
        state.programFilter = nil
        state.countryFilter = "FR"
        #expect(state.visible(rows).map(\.server) == ["b.example.org"])
    }

    @Test(
        "a search matches the program, the city, an address or the server",
        arguments: [("/BIN/TWO", "b.example.org"), (" berlin ", "a.example.com"), ("192.0.2.9", "a.example.com"), ("example.org", "b.example.org")])
    func searchMatchesTheProgramTheCityAnAddressOrTheServer(query: String, expected: String) {
        var state = DestinationsScreenState()
        var ported = record("a.example.com", path: "/bin/one", country: "DE", city: "Berlin")
        ported.addresses = ["192.0.2.9"]
        let rows = [DestinationRow(record: ported, status: nil), DestinationRow(record: record("b.example.org", path: "/bin/two", country: "FR"), status: nil)]
        state.search = query
        #expect(state.visible(rows).map(\.server) == [expected])
    }

    @Test("visible rows are sorted newest first by default")
    func visibleRowsAreSortedNewestFirstByDefault() {
        let state = DestinationsScreenState()
        var older = record("old.example.com")
        older.lastSeen = DestinationsScreenFakes.t0.addingTimeInterval(-10)
        let rows = [DestinationRow(record: older, status: nil), DestinationRow(record: record("new.example.com"), status: nil)]
        #expect(state.visible(rows).map(\.server) == ["new.example.com", "old.example.com"])
    }

    @Test("the filters stay active until they are reset")
    func filtersStayActiveUntilReset() {
        var state = DestinationsScreenState()
        #expect(!state.filtersActive)
        state.search = "   "
        #expect(!state.filtersActive, "blank is not a search")
        state.search = "x"
        #expect(state.filtersActive)
        state.statusFilter = .blocked
        state.programFilter = "p"
        state.countryFilter = "c"
        state.resetFilters()
        #expect(!state.filtersActive)
        #expect(state.search == "")
    }

    @Test("only a failed outcome is kept, as an error")
    func onlyAFailedOutcomeIsKept() {
        var state = DestinationsScreenState()
        state.receive(.done("saved"))
        #expect(state.error == nil)
        state.receive(.failed("no"))
        #expect(state.error == "no")
    }

    @Test("a time filter leaves out places last reached before it")
    func timeFilterLeavesOutPlacesReachedBeforeIt() {
        var state = DestinationsScreenState()
        let now = DestinationsScreenFakes.t0.addingTimeInterval(40 * 86_400)
        var recent = record("recent.example.com")
        recent.lastSeen = now.addingTimeInterval(-60)
        var lastWeek = record("week.example.com")
        lastWeek.lastSeen = now.addingTimeInterval(-3 * 86_400)
        var lastMonth = record("month.example.com")
        lastMonth.lastSeen = now.addingTimeInterval(-20 * 86_400)
        let rows = [recent, lastWeek, lastMonth, record("old.example.com")].map { DestinationRow(record: $0, status: nil) }
        #expect(state.visible(rows, now: now).count == 4)
        state.timeFilter = .week
        #expect(state.filtersActive)
        #expect(state.visible(rows, now: now).map(\.server) == ["recent.example.com", "week.example.com"])
        state.timeFilter = .month
        #expect(state.visible(rows, now: now).count == 3)
        state.resetFilters()
        #expect(state.timeFilter == .all)
    }

    @Test("a held list keeps its order, puts new places last and sorts again when the person asks")
    func heldListKeepsItsOrderUntilThePersonSorts() {
        var state = DestinationsScreenState()
        var first = record("a.example.com")
        first.lastSeen = DestinationsScreenFakes.t0.addingTimeInterval(20)
        var second = record("b.example.com")
        second.lastSeen = DestinationsScreenFakes.t0.addingTimeInterval(10)
        state.hold(state.visible([first, second].map { DestinationRow(record: $0, status: nil) }))
        second.lastSeen = DestinationsScreenFakes.t0.addingTimeInterval(30)
        var third = record("c.example.com")
        third.lastSeen = DestinationsScreenFakes.t0.addingTimeInterval(40)
        let rows = [first, second, third].map { DestinationRow(record: $0, status: nil) }
        #expect(state.visible(rows).map(\.server) == ["a.example.com", "b.example.com", "c.example.com"])
        let before = state.arrangement
        state.sortOrder = [KeyPathComparator(\DestinationRow.server, order: .reverse)]
        #expect(state.arrangement != before)
        #expect(state.visible(rows).map(\.server) == ["c.example.com", "b.example.com", "a.example.com"])
    }
}
