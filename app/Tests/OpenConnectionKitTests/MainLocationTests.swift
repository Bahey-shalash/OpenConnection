import PolicyCore
import Testing
@testable import OpenConnectionKit

/// Where the main window is: its page, the tab of each page and what the sidebar highlights.
struct MainLocationTests {
    @Test("a start destination sets the page and its tab")
    func startDestinationSetsThePageAndItsTab() {
        #expect(MainLocation().section == .home)
        let denied = MainLocation(start: .rules(.denied))
        #expect(denied.section == .rules)
        #expect(denied.ruleScope == .denied)
        let service = MainLocation(start: .status(.service))
        #expect(service.section == .status)
        #expect(service.statusTab == .service)
    }

    @Test(
        "each destination opens its page",
        arguments: [
            (MainDestination.home, MainSection.home), (.activity, .activity), (.apps("/usr/bin/curl"), .apps), (.destinations, .destinations),
            (.alerts, .alerts), (.blocklists, .blocklists),
            (.dns, .dns), (.profiles, .profiles), (.subscriptions(), .subscriptions), (.rules(.all), .rules), (.status(), .status)
        ])
    func eachDestinationOpensItsPage(destination: MainDestination, section: MainSection) {
        var location = MainLocation(start: .dns)
        location.go(destination)
        #expect(location.section == section)
    }

    @Test("a rule category becomes the scope and the search is kept for the list")
    func ruleCategoryBecomesTheScopeAndTheSearchIsKeptForTheList() {
        var location = MainLocation()
        location.go(.rules(.group("g")))
        #expect(location.ruleScope == .group("g"))
        #expect(location.ruleSearch == nil)
        location.go(.rules(.all, search: "curl"))
        #expect(location.ruleScope == .all)
        #expect(location.ruleSearch == "curl")
        location.go(.rules(.denied))
        #expect(location.ruleSearch == "curl", "a request without a search does not clear one the list has not taken")
    }

    @Test("asking for an app selects it, and asking for the page keeps the selection")
    func askingForAnAppSelectsIt() {
        var location = MainLocation()
        location.go(.apps("/usr/bin/curl"))
        #expect(location.selectedApp == "/usr/bin/curl")
        location.go(.home)
        location.go(.apps())
        #expect(location.section == .apps)
        #expect(location.selectedApp == "/usr/bin/curl")
    }

    @Test("the tour opens over the page that shows")
    func tourOpensOverThePageThatShows() {
        var location = MainLocation(start: .dns)
        location.go(.welcome)
        #expect(location.showTour)
        #expect(location.section == .dns)
    }

    @Test("subscriptions highlight blocklists and other pages highlight themselves")
    func subscriptionsHighlightBlocklistsAndOtherPagesHighlightThemselves() {
        var location = MainLocation(start: .subscriptions())
        #expect(location.sidebarRow == .blocklists)
        location.go(.dns)
        #expect(location.sidebarRow == .dns)
    }

    @Test("a sidebar click comes back on the tab left behind")
    func sidebarClickComesBackOnTheTabLeftBehind() {
        var location = MainLocation(start: .rules(.denied))
        location.go(.status(.simulation))
        location.selectRow(.rules)
        #expect(location.section == .rules)
        #expect(location.ruleScope == .denied, "the category stays")
        location.selectRow(.status)
        #expect(location.statusTab == .simulation, "the tab stays")
    }

    @Test("the Go menu brings a page back as it was left")
    func goMenuBringsAPageBackAsItWasLeft() {
        var location = MainLocation(start: .rules(.denied))
        location.go(.page(.home))
        #expect(location.section == .home)
        location.go(.page(.rules))
        #expect(location.section == .rules)
        #expect(location.ruleScope == .denied)
    }

    @Test("a click on the chosen row counts, but not the click that chose it")
    func clickOnTheChosenRowCounts() {
        var clicks = SidebarClicks()
        clicks.chose(.rules, withKeys: false)
        let itself = clicks.ended(on: .rules, current: .rules)
        let second = clicks.ended(on: .rules, current: .rules)
        #expect(!itself && second, "the first click chose it")
        clicks.chose(.blocklists, withKeys: true)
        let first = clicks.ended(on: .blocklists, current: .blocklists)
        let elsewhere = clicks.ended(on: .dns, current: .blocklists)
        #expect(first, "the arrow keys chose it, so the first click counts")
        #expect(!elsewhere, "another row is chosen")
    }
}
