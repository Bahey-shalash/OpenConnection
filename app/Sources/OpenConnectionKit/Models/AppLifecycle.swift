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
    private let service: ServiceConnection
    private let activation: ActivationModel
    private let hotKeys: HotKeyCoordinator
    private let navigator: Navigator
    private let controls: QuickControls
    private let dnsSettings: DNSSettingsFollower
    private var housekeeping: Task<Void, Never>?
    /// The uptime at which ended rules were last removed, or could not be.
    private var lastRemoval = -TimeInterval.infinity
    private var counting: Task<Void, Never>?
    /// The seconds until the first look for an update and between two of them, and between two removals of ended rules.
    private static let firstUpdateCheck: TimeInterval = 5, updateCheckInterval: TimeInterval = 900, retry: TimeInterval = 30
    /// How late a look for an update may be, so that macOS can let it share a wakeup.
    private static let tolerance: TimeInterval = 60
    private var started = false

    init(
        clock: any WallClock, store: RuleStore, alerts: AlertCoordinator, updates: UpdateModel, service: ServiceConnection,
        activation: ActivationModel, hotKeys: HotKeyCoordinator, navigator: Navigator, controls: QuickControls,
        dnsSettings: DNSSettingsFollower
    ) {
        self.clock = clock
        self.store = store
        self.alerts = alerts
        self.updates = updates
        self.service = service
        self.activation = activation
        self.hotKeys = hotKeys
        self.navigator = navigator
        self.controls = controls
        self.dnsSettings = dnsSettings
        let alertWindow = AlertWindowPresenter(
            kind: { [alerts] in alerts.queue.nextKind }, arrivals: { [alerts] in alerts.arrivals },
            isMinimized: { [alerts] in alerts.queue.isMinimized }, willOpen: { [alerts] in alerts.keyboard.leave() },
            farewell: { [alerts] in await alerts.part() })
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
    /// remembered, or every start would add the lists again. Later starts bring the installed ones up to what a newer app ships.
    public func installBuiltInBlocklistsOnce(from directory: URL? = BuiltInBlocklists.bundledDirectory) {
        guard store.mirror.savesSettings, !store.editingLocked, let directory,
            FileManager.default.fileExists(atPath: directory.appendingPathComponent(BuiltInBlocklists.catalogue[0].id + ".txt").path)
        else { return }
        let installed = store.settings.general.builtInBlocklistsInstalled
        do {
            if installed {
                try store.repository.refreshBuiltInBlocklists(from: directory)
            } else {
                try store.installMissingBuiltInBlocklists(from: directory)
                store.settings.general.builtInBlocklistsInstalled = true
            }
        } catch {
            controls.notice =
                installed
                ? tr("The built-in telemetry blocklists could not be updated: %@", errorText(error))
                : tr("The built-in telemetry blocklists could not be added: %@", errorText(error))
        }
    }

    /// Adds the ad list the welcome promised. It says when that fails, and the next start tries again.
    public func addWantedAdList() async {
        do { try await store.mirror.addWantedAdList() } catch { controls.notice = tr("The list that blocks ads could not be added: %@", errorText(error)) }
    }

    /// The app is quitting. After an uninstall that leaves nothing behind, what the app kept goes too. The app keeps nothing else on disk.
    public func willTerminate() {
        if activation.eraser?.hasErased == true { activation.eraser?.eraseTraces() }
    }

    /// True once the housekeeping runs.
    public var backgroundTasksRunning: Bool { housekeeping != nil }
    /// Expired temporary rules and the update check. Nothing else wakes a quiet app by the clock. Idempotent.
    private func startHousekeeping() {
        guard housekeeping == nil else { return }
        let rest = WakeableSleep(clock: clock)
        // Another rule may end sooner than the one this waits for.
        store.repository.onPolicyChange = { rest.wake() }
        housekeeping = Task { [weak self, clock] in
            var nextCheck = clock.uptime() + Self.firstUpdateCheck
            while !Task.isCancelled {
                guard let expiry = self?.removeExpiredRules() else { return }
                await rest.sleep(untilUptime: min(nextCheck, expiry.uptime), or: expiry.date, tolerance: expiry.date == nil ? Self.tolerance : 1)
                guard clock.uptime() >= nextCheck else { continue }
                nextCheck = clock.uptime() + Self.updateCheckInterval
                await self?.updates.checkIfDue()
            }
        }
    }
    /// Removes the rules whose time is over and says when to look again: right after the next rule ends, and after a pause while the last
    /// removal may still fail or come back. The service does not wait for this: a rule stops counting the moment it ends.
    private func removeExpiredRules() -> (date: Date?, uptime: TimeInterval) {
        if clock.uptime() >= lastRemoval + Self.retry, (try? store.removeExpiredRules()) != 0 { lastRemoval = clock.uptime() }
        let again = lastRemoval + Self.retry
        // A rule still counts at its last moment.
        return (store.repository.nextExpiry?.addingTimeInterval(1), again > clock.uptime() ? again : .infinity)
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
