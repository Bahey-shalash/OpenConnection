import PolicyCore
import XCTest
@testable import OpenConnectionKit

/// The one vocabulary of the main window (SRP-CFG-08) and what the navigator does with it (ISP-ACT-02).
@MainActor final class MainNavigationTests: XCTestCase {
    func testEveryLaunchSectionNameMapsToItsDestination() {
        let table: [(String?, MainDestination)] = [
            ("alerts", .alerts), ("simulation", .status(.simulation)), ("service", .status(.service)), ("setup", .status(.components)),
            ("subscriptions", .subscriptions()), ("destinations", .destinations), ("blocklists", .blocklists), ("dns", .dns), ("profiles", .profiles),
            ("maintenance", .rules(.maintenance(.noIdentityCheck))), ("unused", .rules(.maintenance(.unused))),
            ("suggestions", .rules(.suggestion(.alertTimeout))),
            ("denied", .rules(.denied)), ("unapproved", .rules(.unapproved)), ("temporary", .rules(.temporary)), ("all", .rules(.all)), ("rules", .rules(.all)),
            ("active", .rules(.active)), (nil, .activity), ("anything else", .activity)
        ]
        for (name, destination) in table { XCTAssertEqual(MainDestination(launchSection: name), destination, name ?? "nil") }
    }
    func testAStartDestinationSetsThePageAndItsTab() {
        XCTAssertEqual(MainLocation().section, .activity)
        let denied = MainLocation(start: .rules(.denied))
        XCTAssertEqual(denied.section, .rules)
        XCTAssertEqual(denied.ruleScope, .denied)
        let service = MainLocation(start: .status(.service))
        XCTAssertEqual(service.section, .status)
        XCTAssertEqual(service.statusTab, .service)
    }
    func testEachDestinationOpensItsPage() {
        let table: [(MainDestination, MainSection)] = [
            (.activity, .activity), (.destinations, .destinations), (.alerts, .alerts), (.blocklists, .blocklists), (.dns, .dns), (.profiles, .profiles),
            (.subscriptions(), .subscriptions), (.rules(.all), .rules), (.status(), .status)
        ]
        for (destination, section) in table {
            var location = MainLocation(start: .dns)
            location.go(destination)
            XCTAssertEqual(location.section, section)
        }
    }
    func testARuleCategoryBecomesTheScopeAndTheSearchIsKeptForTheList() {
        var location = MainLocation()
        location.go(.rules(.group("g")))
        XCTAssertEqual(location.ruleScope, .group("g"))
        XCTAssertNil(location.ruleSearch)
        location.go(.rules(.all, search: "curl"))
        XCTAssertEqual(location.ruleScope, .all)
        XCTAssertEqual(location.ruleSearch, "curl")
        location.go(.rules(.denied))
        XCTAssertEqual(location.ruleSearch, "curl", "a request without a search does not clear one the list has not taken")
    }
    func testTheTourOpensOverThePageThatShows() {
        var location = MainLocation(start: .dns)
        location.go(.welcome)
        XCTAssertTrue(location.showTour)
        XCTAssertEqual(location.section, .dns)
    }
    func testSubscriptionsHighlightBlocklistsAndOtherPagesThemselves() {
        var location = MainLocation(start: .subscriptions())
        XCTAssertEqual(location.sidebarRow, .blocklists)
        location.go(.dns)
        XCTAssertEqual(location.sidebarRow, .dns)
    }
    func testASidebarClickComesBackOnTheTabLeftBehind() {
        var location = MainLocation(start: .rules(.denied))
        location.go(.status(.simulation))
        location.selectRow(.rules)
        XCTAssertEqual(location.section, .rules)
        XCTAssertEqual(location.ruleScope, .denied, "the category stays")
        location.selectRow(.status)
        XCTAssertEqual(location.statusTab, .simulation, "the tab stays")
    }

    // MARK: the navigator

    private func navigator() -> (AppGraph, () -> [String]) {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        var opened: [String] = []
        graph.navigator.windowOpener = { opened.append($0) }
        return (graph, { opened })
    }
    func testAskingForADestinationOpensTheMainWindowAndKeepsTheRequestUntilTaken() {
        let (graph, opened) = navigator()
        graph.navigator.open(.blocklists)
        XCTAssertEqual(opened(), ["main"])
        XCTAssertEqual(graph.navigator.pending, .blocklists)
        var location = MainLocation()
        graph.navigator.deliverPending(to: &location)
        XCTAssertEqual(location.section, .blocklists)
        XCTAssertNil(graph.navigator.pending, "taken once")
        location.go(.dns)
        graph.navigator.deliverPending(to: &location)
        XCTAssertEqual(location.section, .dns, "nothing pending changes nothing")
    }
    func testShowRulesCarriesTheSearchToTheList() {
        let (graph, opened) = navigator()
        graph.navigator.showRules(for: "curl")
        var location = MainLocation(start: .rules(.denied))
        graph.navigator.deliverPending(to: &location)
        XCTAssertEqual(opened(), ["main"])
        XCTAssertEqual(location.section, .rules)
        XCTAssertEqual(location.ruleScope, .all)
        XCTAssertEqual(location.ruleSearch, "curl")
    }
    func testAGroupByNameOrIdIsLookedUpWhenTheWindowTakesIt() throws {
        let (graph, _) = navigator()
        let group = try graph.store.repository.addGroup(name: "Mine")
        let list = try graph.store.repository.addGroup(name: "List", isBlocklist: true)
        var location = MainLocation()
        graph.navigator.open(.groupNamed("Mine"))
        graph.navigator.deliverPending(to: &location)
        XCTAssertEqual(location.ruleScope, .group(group.id))
        graph.navigator.open(.groupNamed(list.id))
        graph.navigator.deliverPending(to: &location)
        XCTAssertEqual(location.ruleScope, .blocklist(list.id))
        location = MainLocation(start: .dns)
        graph.navigator.open(.groupNamed("Nobody"))
        graph.navigator.deliverPending(to: &location)
        XCTAssertEqual(location.section, .dns, "an unknown group goes nowhere")
        XCTAssertNil(graph.navigator.pending)
    }
    func testASubscribeLinkOffersItsAddressToTheSubscriptionsPage() throws {
        let (graph, opened) = navigator()
        let address = try XCTUnwrap(URL(string: "https://lists.example.com/a.txt"))
        graph.navigator.open(.subscriptions(offering: address))
        var location = MainLocation()
        graph.navigator.deliverPending(to: &location)
        XCTAssertEqual(opened(), ["main"])
        XCTAssertEqual(location.section, .subscriptions)
        XCTAssertEqual(graph.navigator.pendingSubscriptionURL, address)
        graph.navigator.open(.subscriptions())
        graph.navigator.deliverPending(to: &location)
        XCTAssertEqual(graph.navigator.pendingSubscriptionURL, address, "a plain visit does not forget the offer")
    }
    func testWindowsOpenByTheirSceneIdAndSettingsOnAPane() {
        let (graph, opened) = navigator()
        var settingsOpened = 0
        graph.navigator.settingsOpener = { settingsOpened += 1 }
        for window in [AppWindow.main, .monitor, .dnsDashboard, .dnsLog, .controlCenter, .alert, .about] { graph.navigator.open(window) }
        XCTAssertEqual(opened(), ["main", "monitor", "dns-dashboard", "dns-log", "controlcenter", "alert", "about"])
        graph.navigator.showSettings(.dns)
        XCTAssertEqual(graph.navigator.settingsPane, .dns)
        XCTAssertEqual(settingsOpened, 1)
    }
    func testAttachingWindowsAlsoReachesTheAlertWindow() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        XCTAssertFalse(graph.lifecycle.alertWindow.isAttached)
        graph.navigator.attachWindows(open: { _ in }, dismiss: { _ in })
        XCTAssertNotNil(graph.navigator.windowOpener)
        XCTAssertTrue(graph.lifecycle.alertWindow.isAttached)
    }
}
