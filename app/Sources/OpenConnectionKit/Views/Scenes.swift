import SwiftUI
import PolicyCore

/// All windows of the application. The executable target declares `@main` and an app delegate that builds the `AppGraph` once, starts its
/// lifecycle at launch and passes the model here.
public struct OpenConnectionScenes: Scene {
    private let model: AppModel
    private let start: String?
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    public init(model: AppModel) {
        self.model = model
        start = ProcessInfo.processInfo.environment["OPENCONNECTION_START_SECTION"]
    }

    public var body: some Scene {
        Group { windows }
            // The scene, not a window or the menu bar label, hands the window actions to the model when the app starts.
            .onChange(of: ObjectIdentifier(model), initial: true) { [open = openWindow, dismiss = dismissWindow, model] _, _ in
                model.attachWindows(open: { open(id: $0) }, dismiss: { dismiss(id: $0) })
            }
    }

    @SceneBuilder private var windows: some Scene {
        Window("OpenConnection", id: "main") {
            MainWindowView(model: model, start: start)
        }
        .defaultSize(width: 1180, height: 720)
        .commands {
            AboutCommand()
            ProtectionCommands(model: model)
        }
        Window("About OpenConnection", id: "about") { AboutView() }.windowResizability(.contentSize)
        Window("Network Monitor", id: "monitor") { MonitorWindowView(model: model) }.defaultSize(width: 1300, height: 800)
        Window("DNS Encryption Dashboard", id: "dns-dashboard") { DNSDashboardView(model: model) }.defaultSize(width: 900, height: 700)
        Window("DNS Encryption Log", id: "dns-log") { DNSLogView(model: model) }.defaultSize(width: 1000, height: 520)
        Window("Control Center", id: "controlcenter") { MenuBarContent(model: model, detached: true) }.windowResizability(.contentSize)
        Window("Connection Alert", id: "alert") { AlertWindowView(model: model) }.windowResizability(.contentSize).defaultPosition(.topTrailing)
        MenuBarExtra(
            isInserted: Binding(
                get: { model.store.settings.general.showMenuBarExtra },
                set: { newValue in
                    // SwiftUI writes this binding while it updates the menu bar. Writing an unchanged value would re-enter the update.
                    if newValue != model.store.settings.general.showMenuBarExtra { model.store.settings.general.showMenuBarExtra = newValue }
                })
        ) {
            MenuBarContent(model: model)
        } label: {
            MenuBarLabel(model: model)
        }
        .menuBarExtraStyle(.window)
        Settings { SettingsView(model: model) }
    }
}

/// Opens the About window (AboutView), which carries the attribution the location data's licence requires.
struct AboutCommand: Commands {
    @Environment(\.openWindow) private var openWindow
    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About OpenConnection") {
                openWindow(id: "about")
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }
}
