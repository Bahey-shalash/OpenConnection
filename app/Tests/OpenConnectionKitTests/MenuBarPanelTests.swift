import AppKit
import Foundation
import PolicyCore
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// What makes the panel and the item in the menu bar easy to hit and quiet: lines that stay under the pointer, a panel that fits its screen,
/// and an item that does not cry over what a list stops all day.
@MainActor struct MenuBarPanelTests {
    private struct Line: Identifiable, Equatable {
        let id: String
        var figure = 0
    }

    @Test("under the pointer the lines keep their places and still show the newest figures")
    func linesStayUnderThePointer() {
        let held = [Line(id: "a", figure: 1), Line(id: "b", figure: 2), Line(id: "gone", figure: 3)]
        let fresh = [Line(id: "new", figure: 9), Line(id: "b", figure: 8), Line(id: "a", figure: 7)]
        #expect(SteadyLines.shown(fresh, held: held) == [Line(id: "a", figure: 7), Line(id: "b", figure: 8), Line(id: "gone", figure: 3)])
        #expect(SteadyLines.shown(fresh, held: nil) == fresh)
    }

    @Test("a low screen gets a shorter panel")
    func lowScreensGetFewerLines() {
        let low = PanelLines(screenHeight: 665)
        let roomy = PanelLines(screenHeight: 956)
        #expect(low.needs < roomy.needs && low.apps < roomy.apps && low.blocked < roomy.blocked && low.answers < roomy.answers)
        #expect(low.needs > 0 && low.blocked > 0)
    }

    @Test("what a list stops does not flash the item, anything else does")
    func listsDoNotFlashTheItem() async throws {
        let graph = AppGraph.testing()
        let list = try graph.store.repository.addGroup(name: "Ads", isBlocklist: true)
        var entry = Rule(id: "entry", action: .deny, destination: Destination(.domain, "ads.example"))
        entry.groupID = list.id
        try graph.store.repository.add(entry)
        let now = Date()
        let seconds = Int64(now.timeIntervalSince1970)
        let traffic = FakeTraffic()
        traffic.rows = [
            try FakeTraffic.row(
                "1", process: "/usr/bin/curl", host: "ads.example", domain: "ads.example", outcome: .denied, rule: "entry", lastSeen: seconds - 1)
        ]
        graph.monitor.feed.trafficSource = traffic
        await graph.monitor.refresh()
        #expect(graph.monitor.recentlyDenied(now: now).count == 1)
        #expect(graph.home.lastUnexpectedDenial(now: now) == nil)
        traffic.rows.append(try FakeTraffic.row("2", process: "/usr/bin/curl", host: "b.example", domain: "b.example", outcome: .denied, lastSeen: seconds - 5))
        await graph.monitor.refresh()
        #expect(graph.home.lastUnexpectedDenial(now: now) == Date(timeIntervalSince1970: TimeInterval(seconds - 5)))
    }

    @Test("the item keeps its width while the figures and the symbol change, so that the items beside it stay where they are")
    func theItemKeepsItsWidth() {
        let short = MenuBarRates.image(symbol: "shield", total: "7 B/s")
        #expect(short.size == MenuBarRates.image(symbol: "xmark.shield.fill", total: "123.4 MB/s").size)
        let calm = MenuBarRates.image(sent: 7, received: 70, bits: false)
        let warning = MenuBarRates.image(sent: 7, received: 70, bits: false, warning: "xmark.shield.fill")
        #expect(calm.size == warning.size)
        #expect(calm !== warning, "the warning is drawn")
        #expect(short.size.width > 60 && short.isTemplate)
    }
}
