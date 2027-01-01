import SwiftUI
import PolicyCore

/// All windows of the application. The executable target declares `@main` and an app delegate that builds the `AppGraph` once, starts its
/// lifecycle at launch and passes the graph here. Each window's root gets the graph's parts in its environment (`appParts`), and its views
/// declare which of them they read.
public struct OpenConnectionScenes: Scene {
    private let graph: AppGraph
    private let start: MainDestination
    @State private var menuBar = MenuBarKeeper()
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.openSettings) private var openSettings

    public init(graph: AppGraph) {
        self.graph = graph
        start = MainDestination(launchSection: DevelopmentSwitches.current["OPENCONNECTION_START_SECTION"])
    }

    public var body: some Scene {
        // No window opens by itself: the lifecycle opens the main one, except after a login (`AppLifecycle.launch`). macOS does not bring
        // windows back either, or a restart would open them again.
        Group { windows }
            .defaultLaunchBehavior(.suppressed)
            .restorationBehavior(.disabled)
            // The scene, not a window or the menu bar label, hands the window actions to the navigator when the app starts.
            .onChange(of: ObjectIdentifier(graph), initial: true) {
                [open = openWindow, dismiss = dismissWindow, settings = openSettings, navigator = graph.navigator, graph, menuBar] _, _ in
                navigator.settingsOpener = { settings() }
                navigator.activator = { NSApp.activate(ignoringOtherApps: true) }
                navigator.attachWindows(open: { open(id: $0) }, dismiss: { dismiss(id: $0) })
                menuBar.show(graph)
            }
    }

    private func released(@ViewBuilder _ content: @escaping () -> some View) -> some View {
        ReleasedAtRest(rest: graph.rest) { content().appParts(graph) }
    }
    @SceneBuilder private var windows: some Scene {
        Window("OpenConnection", id: AppWindow.main.id) {
            // Opens where it was left. A link is taken here and not by the content, which is gone while the window is closed.
            released { MainWindowView(location: graph.navigator.leftAt ?? MainLocation(start: start)) }
                // A turn later: macOS brings the window that takes the link to the front, over the Settings the link has just opened.
                .onOpenURL { [navigator = graph.navigator] url in Task { navigator.handle(url) } }
        }
        .defaultSize(width: 1180, height: 720)
        .commands {
            AboutCommand()
            UndoCommands(history: graph.history)
            GoCommands(navigator: graph.navigator)
            NewCommands(navigator: graph.navigator, settings: graph.store.settingsStore, sites: graph.destinationsScreen)
            MapCommands(monitor: graph.monitor)
            SidebarCommands()
            ProtectionCommands(
                controls: graph.controls, settings: graph.store.settingsStore, navigator: graph.navigator, repository: graph.store.repository,
                mirror: graph.store.mirror)
            HelpCommands(navigator: graph.navigator)
        }
        Window("About OpenConnection", id: AppWindow.about.id) { AboutView() }.windowResizability(.contentSize)
        Window("Map", id: AppWindow.monitor.id) { released { MonitorWindowView().changeStrip() } }
            .defaultSize(width: 1300, height: 800)
        // The next four are not in the Window menu. The DNS pages have their place in the main window and in Settings, and the last two open by
        // themselves or by a shortcut.
        Window("DNS Dashboard", id: AppWindow.dnsDashboard.id) { released { DNSDashboardView().changeStrip() } }.defaultSize(width: 900, height: 700)
            .commandsRemoved()
        Window("DNS Log", id: AppWindow.dnsLog.id) { released { DNSLogView().changeStrip() } }.defaultSize(width: 1000, height: 520)
            .commandsRemoved()
        Window("OpenConnection Panel", id: AppWindow.controlCenter.id) { MenuBarContent().sizesItsWindow().appParts(graph) }.windowResizability(.contentMinSize)
            .commandsRemoved()
        Window("Connection Alert", id: AppWindow.alert.id) { AlertWindowView().sizesItsWindow().appParts(graph) }.windowResizability(.contentMinSize)
            .defaultPosition(.top)
            .commandsRemoved()
        Settings { SettingsView().changeStrip().appParts(graph) }
    }
}

/// Keeps the menu bar item for the run of the app.
@MainActor private final class MenuBarKeeper {
    private var item: MenuBarItem?
    func show(_ graph: AppGraph) {
        guard item == nil else { return }
        item = MenuBarItem(
            model: graph.menuBar, navigator: graph.navigator,
            parts: MenuBarItem.Parts(
                panel: { FirstClickView(rootView: MenuBarContent(isUnderItem: true).sizesItsWindow().menuBarGround().appParts(graph)) },
                callout: { answer, close in
                    FirstClickView(rootView: ClickCallout(answer: answer, close: close).sizesItsWindow().menuBarGround().appParts(graph))
                },
                menu: { NSHostingMenu(rootView: MenuBarItemMenuContent().appParts(graph)) }))
    }
}

/// A window's content, for as long as the app has a window. SwiftUI keeps the content of a closed window for the rest of the run, with every
/// table, chart and map in it. Here it goes a few seconds after the last window closed and is built again when one opens.
struct ReleasedAtRest<Content: View>: View {
    let rest: BackgroundRest
    @ViewBuilder let content: () -> Content
    var body: some View { if rest.isResting { Color.clear } else { content() } }
}

extension View {
    /// Puts the graph's parts in the environment of a window's views. The one place they are handed over: a view asks for a part by its
    /// type with `@Environment`, and `AppPartsInEnvironmentTests` checks that every part a view asks for is listed here.
    func appParts(_ graph: AppGraph) -> some View {
        environment(graph.store.settingsStore)
            .environment(graph.store.repository)
            .environment(graph.store.mirror)
            .environment(graph.alerts)
            .environment(graph.monitor)
            .environment(graph.monitorActions)
            .environment(graph.rulesScreen)
            .environment(graph.destinationsScreen)
            .environment(graph.appsScreen)
            .environment(graph.home)
            .environment(graph.profiles)
            .environment(graph.network)
            .environment(graph.activation)
            .environment(graph.simulation)
            .environment(graph.programAccess)
            .environment(graph.service)
            .environment(graph.verdicts)
            .environment(graph.updates)
            .environment(graph.backup)
            .environment(graph.policyFile)
            .environment(graph.dns)
            .environment(graph.destinations)
            .environment(graph.lists)
            .environment(graph.hotKeys)
            .environment(graph.navigator)
            .environment(graph.controls)
            .environment(graph.menuBar)
            .environment(graph.history)
            .environment(graph.dnsTest)
            .environment(graph.dnsSettings)
            .disclosureGroupStyle(.wholeRow)
    }
}

extension OpenWindowAction {
    /// Opens one of the app's windows.
    func callAsFunction(_ window: AppWindow) { callAsFunction(id: window.id) }
}

/// Opens the About window (AboutView), which carries the attribution the location data's licence requires.
struct AboutCommand: Commands {
    @Environment(\.openWindow) private var openWindow
    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About OpenConnection") {
                openWindow(.about)
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }
}
