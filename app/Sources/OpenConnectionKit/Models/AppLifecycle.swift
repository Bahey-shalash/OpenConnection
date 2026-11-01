import Clocks
import Foundation
import PolicyCore

/// What runs because the app runs, with or without a window: the one-second ticker, the installed service's connection, the built-in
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
    private var ticker: Task<Void, Never>?
    private var started = false

    init(
        clock: any WallClock, store: RuleStore, alerts: AlertCoordinator, updates: UpdateModel, destinations: DestinationLog, service: ServiceConnection,
        activation: ActivationModel, hotKeys: HotKeyCoordinator, navigator: Navigator, controls: QuickControls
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
        alertWindow = AlertWindowPresenter(kind: { [alerts] in alerts.nextKind })
    }

    /// The app has launched. Reads the launch environment, then starts. `demo` fills the app with synthetic content when the environment
    /// asks for it. Idempotent.
    func launch(environment: [String: String], demo: () -> Void) {
        // Checks in a test machine: the same requests as the Install and Activate buttons, e.g. "filterExtension,dnsProxy".
        let activate = (environment["OPENCONNECTION_ACTIVATE"] ?? "").split(separator: ",").compactMap { ActivationComponent(rawValue: String($0)) }
        guard start(activating: activate) else { return }
        if environment["OPENCONNECTION_DEMO"] == "1" { demo() }
    }

    /// Starts the background work: the ticker, the installed service's connection, the built-in lists of an unsigned build, the
    /// global shortcuts and the extension status, then the requested activations. Returns false when already started.
    @discardableResult public func start(activating components: [ActivationComponent] = []) -> Bool {
        guard !started else { return false }
        started = true
        startTicker()
        connectToInstalledService()
        if ServiceConnection.signingTeam() == nil { installBuiltInBlocklistsOnce() }
        applyHotKeys()
        Task {
            await activation.refreshFromSystem()
            for component in components { await activation.activate(component) }
        }
        return true
    }

    /// Gives the app the host's window actions, used by links, shortcuts and the alert window. The scenes call it at launch;
    /// a window may call it again, which only replaces the actions.
    public func attachWindows(open: @escaping (String) -> Void, dismiss: @escaping (String) -> Void) {
        navigator.windowOpener = open
        alertWindow.attach(open: open, dismiss: dismiss)
    }

    /// Registers the saved global shortcuts. Called at launch and after the shortcuts change.
    public func applyHotKeys() {
        hotKeys.perform = { [navigator] action in
            switch action {
            case .controlCenter: navigator.windowOpener?("controlcenter")
            case .monitor: navigator.windowOpener?("monitor")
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
    /// when this build has no list files, and never repeated, so a list the person deleted stays deleted.
    public func installBuiltInBlocklistsOnce(from directory: URL? = BuiltInBlocklists.bundledDirectory) {
        guard !store.settings.general.builtInBlocklistsInstalled, !store.editingLocked, let directory,
            FileManager.default.fileExists(atPath: directory.appendingPathComponent(BuiltInBlocklists.catalogue[0].id + ".txt").path)
        else { return }
        do {
            try store.installMissingBuiltInBlocklists(from: directory)
            store.settings.general.builtInBlocklistsInstalled = true
        } catch { controls.notice = tr("The built-in telemetry blocklists could not be added:") + " \(error)" }
    }

    /// True once the one-second ticker runs.
    public var backgroundTasksRunning: Bool { ticker != nil }
    /// One shared one-second heartbeat for alert countdowns and expiry of temporary rules. Idempotent.
    private func startTicker() {
        guard ticker == nil else { return }
        ticker = Task { [weak self, clock] in
            var n = 0
            while !Task.isCancelled {
                try? await clock.sleep(for: 1)
                guard let self else { return }
                await self.alerts.tick()
                n += 1
                if n == 5 || n % 900 == 0 { await self.updates.checkIfDue() }
                if n % 30 == 0 { _ = try? self.store.removeExpiredRules() }
                if n % 10 == 0 { self.destinations.saveIfNeeded() }
            }
        }
    }
}
