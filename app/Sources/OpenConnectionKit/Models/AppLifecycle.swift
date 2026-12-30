import Clocks
import Foundation
import PolicyCore

/// What runs because the app runs, with or without a window: the housekeeping, the countdown of an alert, the installed service's connection, the built-in
/// lists, the global shortcuts, the alert window and the extension status. Started once at launch by the app delegate, never by a view,
/// so all of it works with the main window closed and the menu bar item hidden (BUG-ACT-01, BUG-ACT-02).
@MainActor public final class AppLifecycle {
    /// Opens and closes the alert window as alerts come and go, with or without the menu bar item.
    public let alertWindow: AlertWindowPresenter
    private let clock: any WallClock
    private let store: RuleStore
    private let alerts: AlertCoordinator
    private let updates: UpdateModel
    private let destinations: DestinationLog
    private let service: ServiceConnection
    private let activation: ActivationModel
    private let hotKeys: HotKeyCoordinator
    private let navigator: Navigator
    private let controls: QuickControls
    private let dnsSettings: DNSSettingsFollower
    private var housekeeping: Task<Void, Never>?
    private var counting: Task<Void, Never>?
    /// The seconds between two rounds of housekeeping, and until the first look for an update.
    private static let interval: TimeInterval = 30, firstUpdateCheck: TimeInterval = 5
    private static let updateCheckInterval: TimeInterval = 900
    /// Writing the destinations writes all of them. With no window to show the file from, that is done less often: what a crash would lose is
    /// read again from the service.
    private static let quietSaveInterval: TimeInterval = 300
    /// One of the app's windows is open.
    var hasWindow: () -> Bool = { true }
    private var started = false

    init(
        clock: any WallClock, store: RuleStore, alerts: AlertCoordinator, updates: UpdateModel, destinations: DestinationLog, service: ServiceConnection,
        activation: ActivationModel, hotKeys: HotKeyCoordinator, navigator: Navigator, controls: QuickControls,
        dnsSettings: DNSSettingsFollower
    ) {
        self.clock = clock
        self.store = store
        self.alerts = alerts
        self.updates = updates
        self.destinations = destinations
        self.service = service
        self.activation = activation
        self.hotKeys = hotKeys
        self.navigator = navigator
        self.controls = controls
        self.dnsSettings = dnsSettings
        let alertWindow = AlertWindowPresenter(kind: { [alerts] in alerts.queue.nextKind })
        self.alertWindow = alertWindow
        navigator.onWindowsAttached = { open, dismiss in alertWindow.attach(open: open, dismiss: dismiss) }
    }

    /// The app has launched. Reads the developer switches, then starts. `demo` fills the app with synthetic content when a switch
    /// asks for it. The main window opens unless macOS opened the app at login: then the app stays in the menu bar. Idempotent.
    func launch(switches: DevelopmentSwitches, atLogin: Bool = false, demo: () -> Void) {
        // Checks in a test machine: the same requests as the Install and Activate buttons, e.g. "filterExtension,dnsProxy".
        let activate = (switches["OPENCONNECTION_ACTIVATE"] ?? "").split(separator: ",").compactMap { ActivationComponent(rawValue: String($0)) }
        guard start(activating: activate) else { return }
        if switches["OPENCONNECTION_DEMO"] == "1" { demo() }
        if !atLogin { navigator.open(.main) }
    }

    /// Starts the background work: the housekeeping, the installed service's connection, the built-in lists of an unsigned build, the
    /// global shortcuts and the extension status, then the requested activations. Returns false when already started.
    @discardableResult public func start(activating components: [ActivationComponent] = []) -> Bool {
        guard !started else { return false }
        started = true
        controls.beginStart()
        startHousekeeping()
        alerts.countdown.onStart = { [weak self] in self?.countDown() }
        countDown()
        connectToInstalledService()
        if ServiceConnection.signingTeam() == nil { installBuiltInBlocklistsOnce() }
        applyHotKeys()
        store.settingsStore.onHotKeysChange = { [weak self] in self?.applyHotKeys() }
        Task {
            await activation.refreshFromSystem()
            dnsSettings.settingsMayHaveChanged()
            for component in components { await activation.activate(component) }
        }
        return true
    }

    /// Registers the saved global shortcuts. Called at launch and whenever they change: recorded, reset or read from a backup.
    public func applyHotKeys() {
        hotKeys.perform = { [navigator] action in
            switch action {
            case .controlCenter: navigator.open(.controlCenter)
            case .monitor: navigator.open(.monitor)
            }
        }
        hotKeys.apply(store.settings.hotKeys)
    }

    /// A signed build talks to the policy service installed next to it, as the vendor's app does; nothing to type in. Called by
    /// `start()`, never from an initializer: SwiftUI re-runs the App's initializers and every throwaway model would start its own
    /// polling connection (seen in the VM as a busy app with an empty window).
    private func connectToInstalledService() {
        guard !service.authenticated, !service.busy, !service.configured, let team = ServiceConnection.signingTeam(),
            service.useInstalledService(team: team)
        else { return }
        service.connect()
    }

    /// Installs the shipped telemetry blocklists the first time (into the service's configuration when connected). Skipped
    /// when this build has no list files, and never repeated, so a list the person deleted stays deleted. Skipped too while that could not be
    /// remembered, or every start would add the lists again.
    public func installBuiltInBlocklistsOnce(from directory: URL? = BuiltInBlocklists.bundledDirectory) {
        guard !store.settings.general.builtInBlocklistsInstalled, store.mirror.savesSettings, !store.editingLocked, let directory,
            FileManager.default.fileExists(atPath: directory.appendingPathComponent(BuiltInBlocklists.catalogue[0].id + ".txt").path)
        else { return }
        do {
            try store.installMissingBuiltInBlocklists(from: directory)
            store.settings.general.builtInBlocklistsInstalled = true
        } catch { controls.notice = tr("The built-in telemetry blocklists could not be added: %@", errorText(error)) }
    }

    /// The app is quitting: writes what the next round would have written.
    /// After an uninstall that leaves nothing behind it writes nothing, and what the app wrote since then goes too.
    public func willTerminate() {
        if activation.eraser?.hasErased == true { activation.eraser?.eraseTraces() } else { destinations.saveIfNeeded() }
    }

    /// True once the housekeeping runs.
    public var backgroundTasksRunning: Bool { housekeeping != nil }
    /// Expired temporary rules, the destinations file and the update check. Nothing else wakes a quiet app by the clock. Idempotent.
    private func startHousekeeping() {
        guard housekeeping == nil else { return }
        housekeeping = Task { [weak self, clock] in
            try? await clock.sleep(for: Self.firstUpdateCheck)
            await self?.updates.checkIfDue()
            var sinceCheck: TimeInterval = 0
            var sinceSave: TimeInterval = 0
            while !Task.isCancelled {
                try? await clock.sleep(for: Self.interval)
                guard let self else { return }
                _ = try? self.store.removeExpiredRules()
                sinceSave += Self.interval
                if self.hasWindow() || sinceSave >= Self.quietSaveInterval {
                    sinceSave = 0
                    self.destinations.saveIfNeeded()
                }
                sinceCheck += Self.interval
                if sinceCheck >= Self.updateCheckInterval {
                    sinceCheck = 0
                    await self.updates.checkIfDue()
                }
            }
        }
    }
    /// Counts the alert in front down, once a second and only while one counts.
    private func countDown() {
        guard counting == nil, alerts.countdown.isCounting else { return }
        counting = Task { [weak self, clock] in
            while let self, self.alerts.countdown.isCounting {
                try? await clock.sleep(for: 1)
                await self.alerts.tick()
            }
            self?.counting = nil
        }
    }
}
