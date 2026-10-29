import Clocks
import FileSystemPort
import SwiftUI
import PolicyCore

/// All windows of the application. The executable target declares `@main` and an app delegate that builds the model once with
/// `makeModel`, starts it at launch with `launch` and passes it here.
public struct OpenConnectionScenes: Scene {
    private let model: AppModel
    private let start: String?
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    /// Builds the one model of the process. Call it once, from the app delegate: SwiftUI re-runs the App's body and this
    /// type's initializer, and every model built there would start its own polling connection.
    /// `clock` and `fileSystem` are the process's, built once by the executable's composition root; every model and store takes them from here.
    /// `activatorFactory` builds the real system-extension controller. It is called only when the user asks to install or activate.
    public static func makeModel(
        clock: any WallClock, fileSystem: any FileSystem, activatorFactory: (@MainActor (AppModel) -> any SystemExtensionActivating)? = nil
    ) -> AppModel {
        RegistrableDomain.loadBundledIfAvailable()
        let model = AppModel(
            persistence: AppModel.defaultPersistence(fileSystem: fileSystem), updater: PackageUpdater.make(clock: clock, fileSystem: fileSystem),
            destinationLogURL: DestinationLog.defaultURL, clock: clock, fileSystem: fileSystem)
        if let activatorFactory { model.installActivatorFactory { activatorFactory(model) } }
        if let paneName = ProcessInfo.processInfo.environment["OPENCONNECTION_SETTINGS_PANE"], let pane = SettingsPane(rawValue: paneName) {
            model.settingsPane = pane
        }
        return model
    }

    /// Starts the background work at launch, from the app delegate, whatever windows or menu bar items exist. Idempotent.
    public static func launch(_ model: AppModel) {
        let env = ProcessInfo.processInfo.environment
        // Checks in a test machine: the same requests as the Install and Activate buttons, e.g. "filterExtension,dnsProxy".
        let activate = (env["OPENCONNECTION_ACTIVATE"] ?? "").split(separator: ",").compactMap { ActivationComponent(rawValue: String($0)) }
        guard model.start(activating: activate) else { return }
        if env["OPENCONNECTION_DEMO"] == "1" { Task { await Demo.populate(model) } }
    }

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

/// Optional synthetic content for screenshots and exploration, enabled with OPENCONNECTION_DEMO=1.
@MainActor enum Demo {
    static func populate(_ model: AppModel) async {
        if model.store.rules.isEmpty { try? SampleData.load(into: model.store) }
        if model.profiles.profiles.isEmpty {
            _ = try? model.profiles.create(name: "Home", mode: .silentAllow, networks: [NetworkMatch(wifiSSID: "Example Wi-Fi")])
            _ = try? model.profiles.create(name: "Travel", mode: .interactive)
        }
        DemoData.installGeoAndDNS(in: model)
        await DemoHistory.install(in: model)
        model.verdicts.denyTemporarily(processPath: "/usr/bin/ssh")
        model.simulation.processPath = "/usr/bin/curl"
        model.simulation.hostname = "files.example.org"
        model.simulation.simulate()
    }
}
