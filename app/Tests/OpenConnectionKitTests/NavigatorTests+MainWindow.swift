import Foundation
import PolicyCore
import Testing
@testable import OpenConnectionKit

/// What the navigator does with a request for the main window (ISP-ACT-02), and BUG-ACT-04, BUG-CFG-06: a request stays on the model
/// until the main window consumes it, so a window created by the request itself still receives it.
extension NavigatorTests {
    private func navigator() -> (AppGraph, () -> [String]) {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        var opened: [String] = []
        graph.navigator.windowOpener = { opened.append($0) }
        return (graph, { opened })
    }

    @Test("asking for a destination opens the main window and keeps the request until it is taken")
    func askingForADestinationOpensTheMainWindowAndKeepsTheRequestUntilTaken() {
        let (graph, opened) = navigator()
        graph.navigator.open(.blocklists)
        #expect(opened() == ["main"])
        #expect(graph.navigator.pending == .blocklists)
        var location = MainLocation()
        graph.navigator.deliverPending(to: &location)
        #expect(location.section == .blocklists)
        #expect(graph.navigator.pending == nil, "taken once")
        location.go(.dns)
        graph.navigator.deliverPending(to: &location)
        #expect(location.section == .dns, "nothing pending changes nothing")
    }

    @Test("showing rules carries the search to the list")
    func showingRulesCarriesTheSearchToTheList() {
        let (graph, opened) = navigator()
        graph.navigator.showRules(for: "curl")
        var location = MainLocation(start: .rules(.denied))
        graph.navigator.deliverPending(to: &location)
        #expect(opened() == ["main"])
        #expect(location.section == .rules)
        #expect(location.ruleScope == .all)
        #expect(location.ruleSearch == "curl")
    }

    @Test("a new rule from the menu gets its sheet also where the suggested rules show")
    func newRuleLeavesTheSuggestedRules() {
        let (graph, _) = navigator()
        var location = MainLocation(start: .rules(.proposed))
        graph.navigator.leftAt = location
        graph.navigator.makeRule()
        graph.navigator.deliverPending(to: &location)
        #expect(location.section == .rules)
        #expect(location.ruleScope == .all, "that page has no sheet for a rule")
        #expect(graph.navigator.wantsNewRule)
        location.go(.rules(.denied))
        graph.navigator.leftAt = location
        graph.navigator.makeRule()
        graph.navigator.deliverPending(to: &location)
        #expect(location.ruleScope == .denied, "every other list has it")
    }

    @Test("showing rules keeps the search and the page on the model")
    func showingRulesKeepsTheSearchAndThePageOnTheModel() {
        let model = AppGraph.testing(notifier: RecordingNotifier())
        model.navigator.showRules(for: "curl")
        #expect(model.navigator.pending == .rules(.all, search: "curl"))
    }

    @Test("a link request is also kept until the window takes it")
    func linkRequestIsAlsoKeptUntilTheWindowTakesIt() throws {
        let model = AppGraph.testing(notifier: RecordingNotifier())
        model.navigator.windowOpener = { _ in }
        _ = model.navigator.handle(try #require(URL(string: "openconnection://configuration/show-rules?filter=denied")))
        #expect(model.navigator.pending != nil, "set before the window opens and still there when it appears")
    }

    @Test("a group by name or id is looked up when the window takes it")
    func groupByNameOrIdIsLookedUpWhenTheWindowTakesIt() throws {
        let (graph, _) = navigator()
        let group = try graph.store.repository.addGroup(name: "Mine")
        let list = try graph.store.repository.addGroup(name: "List", isBlocklist: true)
        var location = MainLocation()
        graph.navigator.open(.groupNamed("Mine"))
        graph.navigator.deliverPending(to: &location)
        #expect(location.ruleScope == .group(group.id))
        graph.navigator.open(.groupNamed(list.id))
        graph.navigator.deliverPending(to: &location)
        #expect(location.ruleScope == .blocklist(list.id))
        location = MainLocation(start: .dns)
        graph.navigator.open(.groupNamed("Nobody"))
        graph.navigator.deliverPending(to: &location)
        #expect(location.section == .dns, "an unknown group goes nowhere")
        #expect(graph.navigator.pending == nil)
        #expect(graph.navigator.linkMessage == tr("No rule group named “%@”.", "Nobody"), "and the window says why")
    }

    @Test("a subscribe link offers its address to the subscriptions page")
    func subscribeLinkOffersItsAddressToTheSubscriptionsPage() throws {
        let (graph, opened) = navigator()
        let address = try #require(URL(string: "https://lists.example.com/a.txt"))
        graph.navigator.open(.subscriptions(offering: address))
        var location = MainLocation()
        graph.navigator.deliverPending(to: &location)
        #expect(opened() == ["main"])
        #expect(location.section == .subscriptions)
        #expect(graph.navigator.pendingSubscriptionURL == address)
        graph.navigator.open(.subscriptions())
        graph.navigator.deliverPending(to: &location)
        #expect(graph.navigator.pendingSubscriptionURL == address, "a plain visit does not forget the offer")
    }

    @Test("windows open by their scene id and settings on a pane")
    func windowsOpenByTheirSceneIdAndSettingsOnAPane() {
        let (graph, opened) = navigator()
        var settingsOpened = 0
        graph.navigator.settingsOpener = { settingsOpened += 1 }
        for window in [AppWindow.main, .monitor, .dnsDashboard, .dnsLog, .controlCenter, .alert, .about] { graph.navigator.open(window) }
        #expect(opened() == ["main", "monitor", "dns-dashboard", "dns-log", "controlcenter", "alert", "about"])
        graph.navigator.showSettings(.dns)
        #expect(graph.navigator.settingsPane == .dns)
        #expect(settingsOpened == 1)
    }

    @Test("attaching windows also reaches the alert window")
    func attachingWindowsAlsoReachesTheAlertWindow() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        #expect(!graph.lifecycle.alertWindow.isAttached)
        graph.navigator.attachWindows(open: { _ in }, dismiss: { _ in })
        #expect(graph.navigator.windowOpener != nil)
        #expect(graph.lifecycle.alertWindow.isAttached)
    }
}
