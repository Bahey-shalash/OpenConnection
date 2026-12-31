import AppKit
import SharedTestSupport
import SwiftUI
import Testing

@testable import OpenConnectionKit

/// Each window's root draws with the graph's parts in its environment: a part it or its children ask for and do not get would stop the
/// test process here, instead of the app when that window first opens.
///
/// It draws SwiftUI in an `NSHostingView`, which needs a window-server session and the process's one `NSApplication`, and its views read the
/// system (app icons through `NSWorkspace`): an integration suite. A test here passes when the draw returns.
@Suite(.tags(.integration)) @MainActor struct WindowRootsInEnvironmentIntegrationTests {
    private func draw(_ view: some View) {
        let host = NSHostingView(rootView: view.frame(width: 1200, height: 800))
        host.frame = NSRect(x: 0, y: 0, width: 1200, height: 800)
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
    }

    @Test("what opens under the menu bar item draws")
    func whatOpensUnderTheMenuBarItemDraws() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        draw(MenuBarContent().appParts(graph))
        draw(ClickCallout(answer: .turnOff, close: {}).appParts(graph))
        draw(ClickCallout(answer: .unblock, close: {}).appParts(graph))
    }

    @Test("the alert and DNS windows draw")
    func alertAndDNSWindowsDraw() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        draw(AlertWindowView().appParts(graph))
        draw(DNSDashboardView().appParts(graph))
        draw(DNSLogView().appParts(graph))
    }

    @Test("the About window asks for nothing")
    func aboutWindowAsksForNothing() { draw(AboutView()) }

    @Test("the Settings window draws")
    func settingsWindowDraws() {
        draw(SettingsView().appParts(AppGraph.testing(notifier: RecordingNotifier())))
    }

    @Test("every page of the main window draws")
    func everyPageOfTheMainWindowDraws() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        graph.store.settings.general.welcomeShown = true
        let pages: [MainDestination] = [
            .destinations, .alerts, .rules(.all), .rules(.denied), .blocklists, .subscriptions(), .dns, .profiles, .status(.components), .status(.service),
            .status(.simulation), .activity, .home, .apps("/usr/bin/curl")
        ]
        for page in pages { draw(MainWindowView(start: page).appParts(graph)) }
    }

    /// A group without a title gets an empty row 0 points high above it. Nobody sees it, but VoiceOver counts it: Home was "Row 2 of 11".
    @Test("the sidebar has no row that cannot be seen")
    func sidebarHasNoRowThatCannotBeSeen() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        graph.store.settings.general.welcomeShown = true
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentViewController = NSHostingController(rootView: MainWindowView().appParts(graph))
        window.setContentSize(NSSize(width: 1200, height: 800))
        window.layoutIfNeeded()
        let sidebar = try #require(window.contentView.flatMap { outlines(in: $0).first })
        let heights = (0..<sidebar.numberOfRows).map { sidebar.rect(ofRow: $0).height }
        #expect(heights.count == 10, "nine pages and the title Advanced")
        #expect(heights.allSatisfy { $0 > 0 })
    }
    /// A notice wraps to one word a line at the narrowest width SwiftUI asks for, and that height became the least height of the page: with
    /// protection off, the Rules page pushed the sidebar and its own first rows out of the top of the window.
    @Test("a page with a long notice stays inside the window")
    func pageWithLongNoticeStaysInsideTheWindow() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        graph.store.settings.general.welcomeShown = true
        graph.store.settings.general.filterEnabled = false
        let size = NSSize(width: WindowLayout.main, height: 640)
        for page in [MainDestination.rules(.all), .blocklists, .profiles, .dns, .status(.service)] {
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            let host = NSHostingView(rootView: MainWindowView(start: page).appParts(graph))
            window.contentView = host
            window.setContentSize(size)
            window.layoutIfNeeded()
            #expect(host.fittingSize.height <= size.height, "\(page)")
        }
    }
    private func outlines(in view: NSView) -> [NSOutlineView] { (view as? NSOutlineView).map { [$0] } ?? view.subviews.flatMap(outlines) }

    @Test("the Monitor window draws")
    func monitorWindowDraws() {
        draw(MonitorWindowView().appParts(AppGraph.testing(notifier: RecordingNotifier())))
    }
}
