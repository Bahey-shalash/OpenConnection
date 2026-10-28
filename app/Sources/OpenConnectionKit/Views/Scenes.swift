import SwiftUI
import PolicyCore

/// All windows of the application. The executable target only declares `@main` and returns this.
public struct OpenConnectionScenes: Scene {
    @State private var model: AppModel
    private let start: String?

    /// `activatorFactory` builds the real system-extension controller. It is called only when the user asks to install or activate.
    public init(activatorFactory: (@MainActor (AppModel) -> any SystemExtensionActivating)? = nil) {
        RegistrableDomain.loadBundledIfAvailable()
        let paneName = ProcessInfo.processInfo.environment["OPENCONNECTION_SETTINGS_PANE"]
        let env = ProcessInfo.processInfo.environment
        let model = AppModel(persistence: AppModel.defaultPersistence(), updater: PackageUpdater.make(), destinationLogURL: DestinationLog.defaultURL)
        if let activatorFactory { model.installActivatorFactory { activatorFactory(model) } }
        if let paneName, let pane = SettingsPane(rawValue: paneName) { model.settingsPane = pane }
        _model = State(initialValue: model)
        start = env["OPENCONNECTION_START_SECTION"]
    }

    public var body: some Scene {
        Window("OpenConnection", id: "main") {
            MainWindowView(model: model, start: start).onAppear { model.startBackgroundTasks(); model.connectToInstalledService(); if ServiceConnection.signingTeam() == nil { model.installBuiltInBlocklistsOnce() }; Task {
                    await model.activation.refreshFromSystem()
                    // Checks in a test machine: the same requests as the Install and Activate buttons, e.g. "filterExtension,dnsProxy".
                    for name in (ProcessInfo.processInfo.environment["OPENCONNECTION_ACTIVATE"] ?? "").split(separator: ",") { if let c = ActivationComponent(rawValue: String(name)) { await model.activation.activate(c) } }
                }; if ProcessInfo.processInfo.environment["OPENCONNECTION_DEMO"] == "1" { Task { await Demo.populate(model) } } }
        }
        .defaultSize(width: 1180, height: 720)
        .commands { AboutCommand(); ProtectionCommands(model: model) }
        Window("About OpenConnection", id: "about") { AboutView() }.windowResizability(.contentSize)
        Window("Network Monitor", id: "monitor") { MonitorWindowView(model: model) }.defaultSize(width: 1300, height: 800)
        Window("DNS Encryption Dashboard", id: "dns-dashboard") { DNSDashboardView(model: model) }.defaultSize(width: 900, height: 700)
        Window("DNS Encryption Log", id: "dns-log") { DNSLogView(model: model) }.defaultSize(width: 1000, height: 520)
        Window("Control Center", id: "controlcenter") { MenuBarContent(model: model, detached: true) }.windowResizability(.contentSize)
        Window("Connection Alert", id: "alert") { AlertWindowView(model: model) }.windowResizability(.contentSize).defaultPosition(.topTrailing)
        MenuBarExtra(isInserted: Binding(get: { model.store.settings.general.showMenuBarExtra }, set: { newValue in
            // SwiftUI writes this binding while it updates the menu bar. Writing an unchanged value would re-enter the update.
            if newValue != model.store.settings.general.showMenuBarExtra { model.store.settings.general.showMenuBarExtra = newValue }
        })) {
            MenuBarContent(model: model)
        } label: { MenuBarLabel(model: model) }
        .menuBarExtraStyle(.window)
        Settings { SettingsView(model: model) }
    }
}

/// Opens the About window (AboutView), which carries the attribution the location data's licence requires.
struct AboutCommand: Commands {
    @Environment(\.openWindow) private var openWindow
    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About OpenConnection") { openWindow(id: "about"); NSApp.activate(ignoringOtherApps: true) }
        }
    }
}

/// Optional synthetic content for screenshots and exploration, enabled with OPENCONNECTION_DEMO=1.
@MainActor enum Demo {
    static func populate(_ model: AppModel) async {
        if model.store.rules.isEmpty { try? SampleData.load(into: model.store) }
        if model.profiles.profiles.isEmpty { _ = try? model.profiles.create(name: "Home", mode: .silentAllow, networks: [NetworkMatch(wifiSSID: "Example Wi-Fi")]); _ = try? model.profiles.create(name: "Travel", mode: .interactive) }
        DemoData.installGeoAndDNS(in: model)
        await DemoHistory.install(in: model)
        model.verdicts.denyTemporarily(processPath: "/usr/bin/ssh")
        model.simulation.processPath = "/usr/bin/curl"; model.simulation.hostname = "files.example.org"
        model.simulation.simulate()
    }
}
