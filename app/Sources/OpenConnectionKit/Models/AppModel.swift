import Foundation
import Observation
import AgentClient
import Clocks
import FileSystemPort
import PolicyCore
import PolicyWire
import AppKit

@MainActor @Observable public final class AppModel {
    /// The time of the process, built once by the composition root and handed to every model.
    public let clock: any WallClock
    public let store: RuleStore
    public let router = RoutingPromptSource()
    public let alerts: AlertCoordinator
    public let monitor: MonitorModel
    public let profiles: ProfileController
    public let activation: ActivationModel
    public let simulation: Simulation
    public let service: ServiceConnection
    public let verdicts: TemporaryVerdicts
    public let notifier: any UserNotifying
    public let ruleActions: RuleActionDispatcher
    public let dnsTester: any DNSLookupTesting
    public let updates: UpdateModel
    public let backup: BackupController
    public let dns: DNSDashboardModel
    /// One row per program and server, written to `destinations.csv` while `settings.monitor.recordDestinations` and `recordHistory` are on.
    public let destinations: DestinationLog
    public let fetcher: any SubscriptionFetching
    public var dnsTestResult: DNSTestResult?
    public var updateStatus: String? { updates.statusText }
    public var notice: String?
    /// Set by "Show Rules" actions. The rules list takes it as its search text and clears it.
    public var ruleSearchRequest: String?
    /// Link and hot-key destinations. The main window consumes it.
    public var navigation: NavigationRequest?
    public var settingsPane: SettingsPane = .general
    /// Asks the host to open a window by id. Set by a view that has the `openWindow` action.
    public var windowOpener: ((String) -> Void)?
    public var settingsOpener: (() -> Void)?
    public private(set) var linkMessage: String?
    /// An address from a subscribe link, offered to the Subscriptions page.
    public var pendingSubscriptionURL: URL?
    public let hotKeys: HotKeyCoordinator
    /// Opens and closes the alert window as alerts come and go, with or without the menu bar item.
    public let alertWindow: AlertWindowPresenter

    public init(
        persistence: any ConfigurationPersisting = InMemoryPersistence(), activator: (any SystemExtensionActivating)? = nil,
        activatorFactory: (@MainActor () -> any SystemExtensionActivating)? = nil, dnsTester: any DNSLookupTesting = UnavailableDNSLookupTester(),
        updater: any SoftwareUpdating = UnconfiguredUpdater(), fetcher: any SubscriptionFetching = UnavailableSubscriptionFetcher(),
        notifier: (any UserNotifying)? = nil, hotKeyRegistrar: (any HotKeyRegistering)? = nil, adminAuthorizer: any AdminAuthorizing = SystemAdminAuthorizer(),
        backupVault: (any BackupVaulting)? = nil, destinationLogURL: URL? = nil, clock: any WallClock = SystemClock(),
        fileSystem: any FileSystem = LiveFileSystem()
    ) {
        self.clock = clock
        store = RuleStore(persistence: persistence, clock: clock)
        alerts = AlertCoordinator(clock: clock)
        monitor = MonitorModel(clock: clock)
        service = ServiceConnection(clock: clock)
        dns = DNSDashboardModel(clock: clock)
        destinations = DestinationLog(fileURL: destinationLogURL, clock: clock, fileSystem: fileSystem)
        profiles = ProfileController(store: store)
        activation = ActivationModel(activator: activator ?? StubSystemExtensionActivator(), factory: activator == nil ? activatorFactory : nil)
        simulation = Simulation(store: store, router: router, alerts: alerts)
        verdicts = TemporaryVerdicts(store: store)
        let notifier = notifier ?? SystemNotifier()
        self.notifier = notifier
        ruleActions = RuleActionDispatcher(store: store, notifier: notifier)
        hotKeys = HotKeyCoordinator(registrar: hotKeyRegistrar ?? CarbonHotKeys())
        self.dnsTester = dnsTester
        self.updates = UpdateModel(store: store, updater: updater)
        backup = BackupController(
            store: store, authorizer: adminAuthorizer,
            vault: backupVault ?? DirectoryBackupVault(directory: Self.defaultBackupDirectory(), fileSystem: fileSystem), clock: clock)
        self.fetcher = fetcher
        alertWindow = AlertWindowPresenter(kind: { [alerts] in alerts.nextKind })
        wire()
    }
    /// Gives the model the host's window actions, used by links, shortcuts and the alert window. The scenes call it at launch;
    /// a window may call it again, which only replaces the actions.
    public func attachWindows(open: @escaping (String) -> Void, dismiss: @escaping (String) -> Void) {
        windowOpener = open
        alertWindow.attach(open: open, dismiss: dismiss)
    }
    /// Registers the saved global shortcuts. Call at launch and after the shortcuts change.
    public func applyHotKeys() {
        hotKeys.perform = { [weak self] action in
            switch action {
            case .controlCenter: self?.windowOpener?("controlcenter")
            case .monitor: self?.windowOpener?("monitor")
            }
        }
        hotKeys.apply(store.settings.hotKeys)
    }

    /// Opens what a link asks for. Returns the action, or nil when the link is not ours.
    @discardableResult public func handle(_ url: URL) -> DeepLinkAction? {
        guard let action = DeepLink.parse(url) else { return nil }
        linkMessage = nil
        switch action {
        case .monitor(let focus):
            switch focus {
            case .chart:
                monitor.range = .fiveMinutes
                monitor.filter = .all
            case .totalTraffic24h, .sentTraffic24h, .receivedTraffic24h:
                monitor.range = .day
                monitor.filter = .all
            case .denied24h:
                monitor.range = .day
                monitor.filter = .denied
            case .stalled: linkMessage = "Stalled connections are not tracked yet. The monitor was opened."
            }
            windowOpener?("monitor")
        case .rules(let item, _):
            navigation = NavigationRequest(target: .rules(item))
            windowOpener?("main")
        case .profile(let name):
            if let p = store.profiles.first(where: { $0.name == name }) {
                navigation = NavigationRequest(target: .profile(p.id))
                windowOpener?("main")
            } else {
                linkMessage = "No profile named “\(name)”."
            }
        case .group(let digest):
            navigation = NavigationRequest(target: .groupDigest(digest))
            windowOpener?("main")
        case .settings(let pane):
            if let pane { settingsPane = pane }
            settingsOpener?()
        case .welcome:
            navigation = NavigationRequest(target: .welcome)
            windowOpener?("main")
        case .subscribe(let u):
            navigation = NavigationRequest(target: .subscribe(u))
            windowOpener?("main")
        case .importRules(let u): linkMessage = "Importing rules from \(u.host ?? "a link") is not supported yet. Download the file and use Import Rules."
        case .unsupported(let what): linkMessage = "This link is not supported: \(what)."
        }
        return action
    }

    private func wire() {
        alerts.source = router
        store.onPromptsChanged = { [weak self] in Task { await self?.alerts.refresh() } }
        store.onActiveProfileChange = { [weak self] id in
            self?.activation.activeProfileDidChange(id)
            self?.simulation.refresh()
        }
        alerts.notifier = notifier
        alerts.notificationsEnabled = { [store] kind in
            let n = store.settings.notifications
            switch kind {
            case .connectionAlert: return true
            case .alertTimeout: return n.alertTimeout
            case .profileSwitch: return n.profileSwitching
            case .silentMode: return n.silentModeConnections
            case .subscription: return n.subscriptionUpdates
            case .ruleNotification: return n.enableShowNotificationRules
            }
        }
        alerts.appIsActive = { NSApplication.shared.isActive }
        alerts.newNetworkPending = { [profiles] in profiles.networkQuestion != nil }
        profiles.onSwitch = { [weak self] note in
            guard let self, self.store.settings.notifications.profileSwitching else { return }
            self.notifier.post(kind: .profileSwitch, title: "Profile changed", body: note)
        }
        verdicts.loginSessionID = { [weak self] in self?.service.authenticated == true ? self?.service.sessionID : "sim-session" }
        monitor.onConnections = { [weak self] list in
            guard let self else { return }
            if self.store.settings.monitor.recordsDestinations { self.destinations.merge(list) }
            for c in list {
                self.ruleActions.connectionSeen(id: c.id, ruleID: c.ruleID, process: c.processName, host: c.displayHost, outcome: c.outcome.rawValue)
            }
        }
        simulation.onDecision = { [weak self] flow, decision in
            guard let self, let id = decision.ruleID else { return }
            self.ruleActions.connectionSeen(
                id: flow.id, ruleID: id, process: (flow.process.path as NSString).lastPathComponent, host: flow.verifiedHostnames?.first ?? flow.remoteAddress,
                outcome: decision.action.rawValue)
        }
        alerts.authoring = store
        alerts.settings = { [store] in store.settings.alert }
        alerts.activeProfileID = { [store] in store.activeProfileID }
        alerts.sessionUserID = { [weak self] in self?.service.userID ?? getuid() }
        alerts.markNewRulesUnapproved = { [store] in store.settings.advanced.markNewRulesUnapproved }
        monitor.blocklistRuleIDs = { [store] in
            let b = Set(store.blocklists.map(\.id))
            return Set(store.rules.filter { $0.groupID.map(b.contains) ?? false }.map(\.id))
        }
        dns.includeOtherUsers = { [weak self] in self?.monitor.userScope == .all }
        monitor.readPreferences = { [store] in store.settings.monitor }
        monitor.writePreferences = { [store] in store.settings.monitor = $0 }
        monitor.onRuleUse = { [store] used in for (id, date) in used { store.recordUse(ruleID: id, at: date) } }
        service.onClient = { [weak self] client in
            guard let self else { return }
            self.router.setService(client)
            self.monitor.trafficSource = client
            self.monitor.geo.source = client
            self.dns.source = client
            if let client {
                Task {
                    await self.store.attach(client)
                    self.installBuiltInBlocklistsOnce()
                    self.simulation.refresh()
                }
            } else {
                // A drop that is being retried keeps the service's snapshot read-only. Anything else returns to the local file.
                if self.service.reconnecting { self.store.suspendRemote() } else { self.store.detach() }
                self.simulation.refresh()
            }
        }
        service.onPoll = { [weak self] in
            await self?.alerts.refresh()
            if let self, self.monitorRefreshIsDue() { await self.monitor.refresh(background: true) }
            await self?.store.poll()
        }
        alerts.onAnswered = { [simulation, store] request, action, _ in
            simulation.recordAnswer(request: request, action: action)
            if store.isRemote { Task { await store.poll() } }
        }
    }

    /// The poll runs every two seconds; the Monitor refreshes at the interval of Settings > Monitor ("Refresh every N seconds"),
    /// rounded to the poll. The first call is always due.
    private func monitorRefreshIsDue() -> Bool {
        let now = monitor.clock.now()
        let interval = TimeInterval(max(1, store.settings.monitor.refreshSeconds))
        guard now.timeIntervalSince(lastMonitorRefresh) >= interval - Self.pollSeconds / 2 else { return false }
        lastMonitorRefresh = now
        return true
    }
    private var lastMonitorRefresh = Date.distantPast
    private static let pollSeconds: TimeInterval = 2

    /// Defers creation of the real activator to the user's first install request.
    public func installActivatorFactory(_ factory: @escaping @MainActor () -> any SystemExtensionActivating) {
        activation.setFactory(factory)
    }
    private var ticker: Task<Void, Never>?
    private var started = false
    /// Starts the background work: the ticker, the installed service's connection, the built-in lists of an unsigned build, the
    /// global shortcuts and the extension status, then the requested activations. Called once at launch by the app delegate,
    /// never by a window, so it runs with the main window closed and the menu bar item hidden. Returns false when already started.
    @discardableResult public func start(activating components: [ActivationComponent] = []) -> Bool {
        guard !started else { return false }
        started = true
        startBackgroundTasks()
        connectToInstalledService()
        if ServiceConnection.signingTeam() == nil { installBuiltInBlocklistsOnce() }
        applyHotKeys()
        Task {
            await activation.refreshFromSystem()
            for component in components { await activation.activate(component) }
        }
        return true
    }
    /// A signed build talks to the policy service installed next to it, as the vendor's app does; nothing to type in. Called by
    /// `start()`, never from an initializer: SwiftUI re-runs the App's initializers and every throwaway model would start its own
    /// polling connection (seen in the VM as a busy app with an empty window).
    public func connectToInstalledService() {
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
        } catch { notice = tr("The built-in telemetry blocklists could not be added:") + " \(error)" }
    }
    /// True once the one-second ticker runs.
    public var backgroundTasksRunning: Bool { ticker != nil }
    /// One shared one-second heartbeat for alert countdowns and expiry of temporary rules. Idempotent.
    public func startBackgroundTasks() {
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

    // MARK: quick controls (menu bar and Control Center)
    public var filterEnabled: Bool {
        get { store.settings.general.filterEnabled }
        set {
            store.settings.general.filterEnabled = newValue
            simulation.refresh()
        }
    }
    /// The internet kill switch (LuLu's block mode). The service denies every new connection while it is on.
    public var blockAllTraffic: Bool {
        get { store.settings.general.blockAllTraffic }
        set {
            store.settings.general.blockAllTraffic = newValue
            simulation.refresh()
        }
    }
    public var operationMode: OperationMode {
        get { store.mode }
        set {
            store.mode = newValue
            simulation.refresh()
        }
    }
    public var activeProfileName: String { profiles.active?.name ?? tr("No Profile") }
    public func activateProfile(_ id: String?) {
        do {
            try profiles.activate(id)
            simulation.refresh()
            notice = nil
        } catch { notice = String(describing: error) }
    }
    nonisolated public static func title(for mode: OperationMode) -> String {
        switch mode {
        case .interactive: tr("Alert")
        case .silentAllow: tr("Silent Allow")
        case .silentDeny: tr("Silent Deny")
        }
    }

    /// False while the DNS test is the placeholder that only says no resolver is connected: Settings should not offer "Run Test".
    public var canRunDNSTest: Bool { !(dnsTester is UnavailableDNSLookupTester) }
    /// False while the list fetcher is the placeholder: a local (no service) list cannot be downloaded, only imported from a file.
    /// With the service connected it downloads the lists itself.
    public var canDownloadListsLocally: Bool { !(fetcher is UnavailableSubscriptionFetcher) }
    public func runDNSTest() async {
        let dns = store.settings.dns
        let domain = dns.testDomainIsCustom ? dns.testDomain : "random-\(Int.random(in: 100_000...999_999)).example.com"
        dnsTestResult = await dnsTester.test(domain: domain, settings: dns)
    }
    public func checkForUpdates() async { await updates.check(force: true) }

    /// Where copies made before a restore are kept.
    public static func defaultBackupDirectory() -> URL {
        if let dir = ProcessInfo.processInfo.environment["OPENCONNECTION_STATE_DIR"] { return URL(fileURLWithPath: dir).appendingPathComponent("Backups") }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("OpenConnection/Backups")
    }

    /// Default location for saved state. Overridable for tests and smoke runs.
    public static func defaultPersistence(fileSystem: any FileSystem = LiveFileSystem()) -> any ConfigurationPersisting {
        if let dir = ProcessInfo.processInfo.environment["OPENCONNECTION_STATE_DIR"] {
            return JSONFilePersistence(url: URL(fileURLWithPath: dir).appendingPathComponent("configuration.json"), fileSystem: fileSystem)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        return JSONFilePersistence(url: base.appendingPathComponent("OpenConnection/configuration.json"), fileSystem: fileSystem)
    }
}
