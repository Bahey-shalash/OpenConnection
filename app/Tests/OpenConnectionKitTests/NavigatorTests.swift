@testable import OpenConnectionKit
import Foundation
import Testing

/// What the navigator does with a deep link: the window it opens, the pane, the filter and the message.
@MainActor struct NavigatorTests {
    @Test("the navigator acts on links")
    @MainActor func navigatorActsOnLinks() {
        let model = AppGraph.testing()
        var opened: [String] = []
        model.navigator.windowOpener = { opened.append($0) }
        var settingsOpened = 0
        model.navigator.settingsOpener = { settingsOpened += 1 }
        model.navigator.handle(URL(string: "openconnection://monitor/showDeniedConnectionsWithinLast24Hours")!)
        #expect(model.monitor.filter == .denied)
        #expect(model.monitor.range == .day)
        #expect(opened == ["monitor"])
        model.navigator.handle(URL(string: "openconnection://monitor/selectAndZoomChart")!)
        #expect(model.monitor.range == .fiveMinutes)
        #expect(model.monitor.filter == .all)
        model.navigator.handle(URL(string: "openconnection://configuration/show-rules?filter=denied")!)
        #expect(model.navigator.pending == .rules(.denied))
        #expect(opened.last == "main")
        model.navigator.handle(URL(string: "openconnection://configuration/open-settings?id=dnsencryption")!)
        #expect(model.navigator.settingsPane == .dns)
        #expect(settingsOpened == 1)
        model.navigator.handle(URL(string: "openconnection://configuration/show-profile?name=Nope")!)
        #expect(model.navigator.linkMessage == "No profile named “Nope”.")
        #expect(opened.last == "main", "the window that shows the message is opened")
        model.navigator.dismissLinkMessage()
        #expect(model.navigator.linkMessage == nil)
        _ = try? model.profiles.create(name: "Home")
        model.navigator.handle(URL(string: "openconnection://configuration/show-profile?name=Home")!)
        if case .rules(.profile(let id), _)? = model.navigator.pending {
            #expect(model.store.profiles.first?.id == id)
        } else {
            Issue.record("no profile navigation")
        }
        model.navigator.handle(URL(string: "openconnection://monitor/showStalledConnections")!)
        #expect(model.navigator.linkMessage?.contains("stuck") == true)
        #expect(opened.last == "main", "the Map has a window of its own, and only the main one says why it shows")
        #expect(model.navigator.pending == .activity)
        #expect(model.navigator.handle(URL(string: "https://example.com")!) == nil)
    }

    @Test("a link to the Map shows all it names, whatever was searched before", arguments: ["showDeniedConnectionsWithinLast24Hours", "selectAndZoomChart"])
    func linkToTheMapLeavesNoOldSearch(_ link: String) {
        let graph = AppGraph.testing()
        graph.monitor.search = "zoom"
        graph.monitor.onlyPrivateRelay = true
        graph.monitor.includeLocalNetwork = false
        graph.navigator.handle(URL(string: "openconnection://monitor/" + link)!)
        #expect(graph.monitor.search.isEmpty)
        #expect(!graph.monitor.onlyPrivateRelay)
        #expect(graph.monitor.includeLocalNetwork)
        #expect(graph.monitor.filter == (link.contains("Denied") ? .denied : .all))
        #expect(graph.monitor.range == (link.contains("Denied") ? .day : .fiveMinutes))
    }

    @Test("the app hears of a window before it opens")
    func theAppHearsOfAWindowBeforeItOpens() {
        let navigator = AppGraph.testing().navigator
        var order: [String] = []
        navigator.onOpen = { order.append("told") }
        navigator.windowOpener = { order.append($0) }
        navigator.open(.main)
        #expect(order == ["told", "main"])
        navigator.settingsOpener = { order.append("settings") }
        navigator.openSettings()
        #expect(order == ["told", "main", "told", "settings"])
    }

    @Test("the menu bar panel closes before the app comes forward with a window", arguments: [false, true])
    func thePanelClosesBeforeTheAppComesForward(settings: Bool) async {
        let navigator = AppGraph.testing().navigator
        var order: [String] = []
        navigator.windowOpener = { order.append($0) }
        navigator.settingsOpener = { order.append("settings") }
        navigator.activator = { order.append("in front") }
        navigator.panelCloser = { order.append("closed") }
        if settings { navigator.showSettings(.dns) } else { navigator.open(.main) }
        #expect(order == ["closed"], "macOS first puts the app back that was in front before the panel")
        for _ in 0..<100 where order.count < 3 { await Task.yield() }
        #expect(order == ["closed", "in front", settings ? "settings" : "main"])
        navigator.open(.main)
        #expect(order.count == 4, "without the panel a window opens at once")
    }

    @Test("the panel in a window of its own leaves the one in the menu bar alone")
    func thePanelsOwnWindowClosesNothing() {
        let navigator = AppGraph.testing().navigator
        var order: [String] = []
        navigator.windowOpener = { order.append($0) }
        navigator.panelCloser = { order.append("closed") }
        navigator.open(.controlCenter)
        #expect(order == ["controlcenter"])
    }

    @Test("opening the app from the menu bar keeps the page it was left on")
    func openingTheAppKeepsThePage() {
        let navigator = AppGraph.testing().navigator
        navigator.windowOpener = { _ in }
        navigator.open(.main)
        #expect(navigator.pending == nil)
    }
}
