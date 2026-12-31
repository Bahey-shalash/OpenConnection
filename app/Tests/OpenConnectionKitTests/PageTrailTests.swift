import Testing

@testable import OpenConnectionKit

/// Back, Forward, and pages that a link changed.
@MainActor struct PageTrailTests {
    private let graph = AppGraph.testing()
    private var trail: PageTrail { graph.navigator.trail }
    /// Goes on as a click in the window does.
    private func follow(_ destination: MainDestination, in location: inout MainLocation, narrowing: (@MainActor () -> Void)? = nil) {
        if let narrowing { graph.navigator.open(destination, narrowing: narrowing) } else { graph.navigator.open(destination) }
        graph.navigator.deliverPending(to: &location)
    }

    @Test("Back leads through the pages and Forward returns")
    func backAndForward() {
        var location = MainLocation()
        follow(.apps("/a"), in: &location)
        follow(.rules(.denied), in: &location)
        #expect(trail.back.count == 2)
        follow(.back, in: &location)
        #expect(location.section == .apps && location.selectedApp == "/a")
        follow(.back, in: &location)
        #expect(location.section == .home)
        follow(.back, in: &location)
        #expect(location.section == .home, "nothing is before the first page")
        follow(.forward, in: &location)
        follow(.forward, in: &location)
        #expect(location.section == .rules && location.ruleScope == .denied)
        #expect(trail.ahead.isEmpty)
    }

    @Test("another way forward ends the old one, and the same page is no step")
    func newWayForward() {
        var location = MainLocation()
        follow(.dns, in: &location)
        follow(.back, in: &location)
        follow(.home, in: &location)
        #expect(!trail.ahead.isEmpty, "nothing changed")
        follow(.profiles, in: &location)
        #expect(trail.ahead.isEmpty)
        for _ in 0..<PageTrail.limit {
            follow(.dns, in: &location)
            follow(.home, in: &location)
        }
        #expect(trail.back.count == PageTrail.limit)
    }

    @Test("a tab of Rules is a step, and Back brings the search it had")
    func backKeepsTheSearch() {
        var location = MainLocation(start: .rules(.denied))
        graph.rulesScreen.search = "curl"
        follow(.rules(.unapproved), in: &location)
        graph.rulesScreen.search = "mail"
        follow(.back, in: &location)
        #expect(location.ruleScope == .denied)
        #expect(graph.rulesScreen.search == "curl")
        follow(.forward, in: &location)
        #expect(location.ruleScope == .unapproved)
        #expect(graph.rulesScreen.search == "mail")
    }

    @Test("Back changes only the page it leads to")
    func otherPagesStay() {
        var location = MainLocation(start: .apps())
        follow(.dns, in: &location)
        graph.dns.filterText = "apple"
        graph.destinationsScreen.state.search = "berlin"
        follow(.back, in: &location)
        #expect(graph.destinationsScreen.state.search == "berlin")
        #expect(graph.dns.filterText == "apple")
    }

    @Test("a filter that a link set goes when the page is left, and Back brings it again")
    func linkedFilterIsGivenBack() {
        graph.monitor.search = "mine"
        graph.monitor.range = .fiveMinutes
        var location = MainLocation()
        follow(.activity, in: &location, narrowing: graph.home.narrowToBlocked)
        #expect(graph.monitor.filter == .denied && graph.monitor.search.isEmpty && graph.monitor.range == .day)
        follow(.page(.dns), in: &location)
        #expect(graph.monitor.filter == .all && graph.monitor.search == "mine" && graph.monitor.range == .fiveMinutes)
        follow(.back, in: &location)
        #expect(graph.monitor.filter == .denied && graph.monitor.range == .day)
        follow(.page(.home), in: &location)
        #expect(graph.monitor.filter == .all && graph.monitor.search == "mine", "also after Back")
    }

    @Test("a filter the person changed after the link is theirs")
    func ownFilterStays() {
        var location = MainLocation()
        follow(.activity, in: &location, narrowing: graph.home.narrowToBlocked)
        graph.monitor.search = "example"
        follow(.page(.dns), in: &location)
        #expect(graph.monitor.filter == .denied && graph.monitor.search == "example")
    }

    @Test("the search of Show Rules goes too, with the list it was in")
    func linkedRulesSearch() {
        var location = MainLocation(start: .rules(.denied))
        graph.rulesScreen.search = "mine"
        follow(.page(.apps), in: &location)
        follow(.rules(.all, search: "curl"), in: &location)
        // As the list takes it.
        graph.rulesScreen.search = location.ruleSearch ?? ""
        location.ruleSearch = nil
        follow(.rules(.all, search: "mail"), in: &location)
        graph.rulesScreen.search = location.ruleSearch ?? ""
        location.ruleSearch = nil
        follow(.page(.home), in: &location)
        #expect(graph.rulesScreen.search == "mine", "two links in a row are given back at once")
        #expect(location.ruleScope == .denied)
    }

    @Test("a list of rules picked by a link does not stay, one picked by hand does")
    func linkedScope() {
        var location = MainLocation()
        follow(.rules(.temporary), in: &location)
        follow(.page(.home), in: &location)
        #expect(location.ruleScope == .all)
        follow(.rules(.temporary), in: &location)
        follow(.rules(.denied), in: &location)
        follow(.page(.home), in: &location)
        #expect(location.ruleScope == .denied)
    }

    @Test("the row that is chosen already leads to its first page")
    func topOfARow() {
        var location = MainLocation()
        follow(.subscriptions(), in: &location)
        follow(.top(of: location.sidebarRow), in: &location)
        #expect(location.section == .blocklists)
        follow(.rules(.temporary, search: "curl"), in: &location)
        graph.rulesScreen.search = "curl"
        follow(.top(of: .rules), in: &location)
        #expect(location.ruleScope == .all)
        #expect(graph.rulesScreen.search.isEmpty)
    }
}
