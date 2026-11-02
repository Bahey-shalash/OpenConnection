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

    @Test("the menu bar item and the Control Center draw")
    func menuBarItemAndTheControlCenterDraw() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        draw(MenuBarLabel().appParts(graph))
        draw(MenuBarContent().appParts(graph))
        draw(MenuBarContent(detached: true).appParts(graph))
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
            .status(.simulation), .status(.alerts), .activity
        ]
        for page in pages { draw(MainWindowView(start: page).appParts(graph)) }
    }

    @Test("the Monitor window draws")
    func monitorWindowDraws() {
        draw(MonitorWindowView().appParts(AppGraph.testing(notifier: RecordingNotifier())))
    }
}
