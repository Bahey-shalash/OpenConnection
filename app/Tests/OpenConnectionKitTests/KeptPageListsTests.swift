import Foundation
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// The lists of History, Home and Apps: a redraw with nothing changed works nothing out, and every change shows.
@MainActor struct KeptPageListsTests {
    private let clock = ManualClock()
    private let graph: AppGraph

    init() {
        graph = AppGraph.testing(notifier: RecordingNotifier(), clock: clock)
        graph.appsScreen.readSignature = { _ in nil }
    }
    private func record(_ server: String, _ path: String = "/bin/app", age: TimeInterval = 0, country: String? = nil) -> DestinationRecord {
        var r = DestinationsScreenFakes.record(server, path: path, country: country)
        r.firstSeen = clock.now().addingTimeInterval(-age)
        r.lastSeen = r.firstSeen
        return r
    }

    private var history: DestinationsScreenModel { graph.destinationsScreen }
    private var servers: [String] { history.shown.map(\.server) }
    private func redraw() {
        for _ in 0..<3 { _ = (history.everything.programs.count, history.shown.count, history.shownSelection.count) }
    }

    @Test("History makes, filters and sorts its rows once per change", .shippedCatalogue())
    func historyWorksOncePerChange() {
        graph.destinations.show([record("a.com", "/bin/a", age: 10, country: "DE"), record("b.com", "/bin/b", age: 20)])
        redraw()
        #expect(history.kept.timesWorkedOut == (1, 1))
        #expect(servers == ["a.com", "b.com"])
        #expect(history.everything.programCount == 2 && history.everything.countries == ["DE"])

        var shown = 1
        func changed(_ expected: [String], _ comment: Comment, _ change: () -> Void) {
            change()
            redraw()
            shown += 1
            #expect(servers == expected, comment)
            #expect(history.kept.timesWorkedOut.shown == shown, comment)
        }
        changed(["b.com"], "search") { history.state.search = "b.com" }
        changed(["a.com", "b.com"], "search cleared") { history.state.search = "" }
        changed(["a.com"], "program") { history.state.programFilter = "/bin/a" }
        changed(["a.com"], "country") {
            history.state.programFilter = nil
            history.state.countryFilter = "DE"
        }
        changed(["a.com", "b.com"], "reset") { history.state.resetFilters() }
        changed(["b.com", "a.com"], "sort") { history.state.sortOrder = [KeyPathComparator(\DestinationRow.lastSeen)] }
        changed(["b.com", "a.com"], "held") { history.state.hold(history.shown) }
        changed(["b.com", "a.com"], "outcome") { history.state.statusFilter = .blocked }
        #expect(history.kept.timesWorkedOut.all == 1, "none of these makes the rows again")

        changed(["b.com", "a.com"], "statuses") { history.state.receive(statuses: ["/bin/a\u{1f}a.com": DestinationsScreenFakes.status(.blocked)]) }
        #expect(history.shown.last?.status?.kind == .blocked && history.kept.timesWorkedOut.all == 2)
        changed(["c.com"], "places") { graph.destinations.show([record("c.com")]) }
        #expect(history.everything.rows.count == 1 && history.kept.timesWorkedOut.all == 3)
    }

    @Test("the picked rows follow the selection and the list", .shippedCatalogue())
    func pickedRowsFollow() {
        let a = record("a.com", age: 1)
        let b = record("b.com", age: 2)
        graph.destinations.show([a, b])
        #expect(history.shownSelection.isEmpty)
        history.selection = [a.key]
        #expect(history.shownSelection == [a])
        history.selection = [b.key]
        #expect(history.shownSelection == [b])
        history.state.search = "a.com"
        #expect(history.shownSelection.isEmpty)
    }

    @Test("a time filter drops a row when the clock passes it, and not before", .shippedCatalogue())
    func clockPassesTheTimeFilter() {
        graph.destinations.show([record("new.com"), record("old.com", age: 7 * 86_400 - 100)])
        history.state.timeFilter = .week
        #expect(servers == ["new.com", "old.com"])
        clock.advance(by: 90)
        redraw()
        #expect(servers == ["new.com", "old.com"] && history.kept.timesWorkedOut.shown == 1)
        clock.advance(by: 20)
        #expect(servers == ["new.com"] && history.kept.timesWorkedOut.shown == 2)
        clock.advance(by: -60)
        #expect(servers == ["new.com", "old.com"], "a clock set back shows the row again")
    }

    @Test("at rest History lets go of its rows", .shippedCatalogue())
    func restLetsGo() {
        graph.destinations.show([record("a.com")])
        redraw()
        history.rest()
        redraw()
        #expect(history.kept.timesWorkedOut == (2, 2))
    }

    @Test("Home's day counts move with the clock without reading the places again", .shippedCatalogue())
    func dayCountsMoveWithTheClock() {
        graph.monitor.feed.clock = clock
        graph.destinations.show([record("a.com", "/bin/a"), record("A.com", "/bin/b", age: 86_400 - 60), record("b.com", "/bin/b", age: 100)])
        #expect(graph.home.lastDay == (apps: 2, places: 2))
        clock.advance(by: 120)
        graph.monitor.feed.clock = clock
        #expect(graph.home.lastDay == (apps: 2, places: 2))
        clock.advance(by: 86_400 - 180)
        graph.monitor.feed.clock = clock
        #expect(graph.home.lastDay == (apps: 1, places: 1))
        #expect(graph.home.timesWorkedOut.day == 1)
        graph.destinations.show([])
        #expect(graph.home.lastDay == (apps: 0, places: 0) && graph.home.timesWorkedOut.day == 2)
    }

    @Test("the Apps list is filtered and sorted once per change", .shippedCatalogue())
    func appsListWorksOncePerChange() async {
        let apps = graph.appsScreen
        graph.destinations.show([record("x.com", "/bin/b", age: 10), record("y.com", "/bin/a", age: 20)])
        var worked = 0
        func expect(_ paths: [String], _ comment: Comment) {
            for _ in 0..<3 { #expect(apps.listed.map(\.path) == paths, comment) }
            worked += 1
            #expect(apps.timesListed == worked, comment)
        }
        expect(["/bin/b", "/bin/a"], "first")
        apps.sort = .name
        expect(["/bin/a", "/bin/b"], "sort")
        apps.search = "x.com"
        expect(["/bin/b"], "search")
        apps.search = ""
        apps.sort = .recent
        expect(["/bin/b", "/bin/a"], "back")
        apps.hold(true)
        expect(["/bin/b", "/bin/a"], "held")
        apps.hold(false)
        expect(["/bin/b", "/bin/a"], "released")
        apps.filter = .asks
        expect([], "no standing yet")
        graph.controls.operationMode = .interactive
        await apps.evaluate(showing: nil)
        expect(["/bin/b", "/bin/a"], "standings")
        apps.filter = .all
        expect(["/bin/b", "/bin/a"], "all")
        graph.destinations.show([record("z.com", "/bin/c")])
        expect(["/bin/c"], "places")
        _ = apps.show(app: "/bin/tool")
        expect(["/bin/c", "/bin/tool"], "brought from the Finder")
    }

    @Test("a site that two apps reach counts as one site")
    func siteOfTwoAppsCountsOnce() {
        graph.destinations.show([record("a.com", "/bin/a"), record("a.com", "/bin/b"), record("b.com", "/bin/b")])
        #expect(history.everything.siteCount == 2 && history.everything.programCount == 2)
        #expect(history.everything.rows.count == 3)
    }
}
