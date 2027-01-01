import AppKit
import Clocks
import FileSystemPort
import Foundation
import PolicyCore

/// Everything the app's models need from outside the model layer. `AppGraph.live` builds the real ones; a test passes its own. There are no
/// defaults, so a graph cannot be built with a forgotten part.
public struct AppPorts {
    public var clock: any WallClock
    public var fileSystem: any FileSystem
    public var persistence: any ConfigurationPersisting
    public var activator: any SystemExtensionActivating
    public var nameLookup: any NameLookup
    public var updater: any SoftwareUpdating
    public var fetcher: any SubscriptionFetching
    public var notifier: any UserNotifying
    public var hotKeyRegistrar: any HotKeyRegistering
    public var adminAuthorizer: any AdminAuthorizing
    /// Confirms that programs get more access.
    public var accessAuthorizer: any AdminAuthorizing
    public var backupVault: any BackupVaulting
    public var destinationLogURL: URL?
    public var process: any AppProcess
    /// Where the app leaves a note for the copy that replaces it.
    public var renewalNoteURL: URL
    /// What the app keeps in the person's Library, for an uninstall that leaves nothing behind.
    public var traces: AppTraces
    /// What the process was started with.
    public var arguments: [String]
    public var switches: DevelopmentSwitches

    public init(
        clock: any WallClock, fileSystem: any FileSystem, persistence: any ConfigurationPersisting, activator: any SystemExtensionActivating,
        nameLookup: any NameLookup, updater: any SoftwareUpdating, fetcher: any SubscriptionFetching, notifier: any UserNotifying,
        hotKeyRegistrar: any HotKeyRegistering, adminAuthorizer: any AdminAuthorizing, accessAuthorizer: any AdminAuthorizing,
        backupVault: any BackupVaulting, destinationLogURL: URL?, process: any AppProcess, renewalNoteURL: URL, traces: AppTraces,
        arguments: [String], switches: DevelopmentSwitches
    ) {
        self.clock = clock
        self.fileSystem = fileSystem
        self.persistence = persistence
        self.activator = activator
        self.nameLookup = nameLookup
        self.updater = updater
        self.fetcher = fetcher
        self.notifier = notifier
        self.hotKeyRegistrar = hotKeyRegistrar
        self.adminAuthorizer = adminAuthorizer
        self.accessAuthorizer = accessAuthorizer
        self.backupVault = backupVault
        self.destinationLogURL = destinationLogURL
        self.process = process
        self.renewalNoteURL = renewalNoteURL
        self.traces = traces
        self.arguments = arguments
        self.switches = switches
    }
}

/// The composition root: builds every model of the process once, at launch, outside any `Scene`, and tells them about each other.
/// What runs because the app runs is its `lifecycle`.
@MainActor public final class AppGraph {
    /// The time of the process, handed to every model.
    public let clock: any WallClock
    public let store: RuleStore
    public let router = ServicePromptSource()
    public let alerts: AlertCoordinator
    public let monitor: MonitorScreenModel
    public let profiles: ProfileController
    /// Asks about new networks and says when the service switched the profile.
    public let network: NetworkFollower
    /// Hands the person's Focus to the service.
    public let focus: FocusFollower
    public let activation: ActivationModel
    public let simulation: Simulation
    public let service: ServiceConnection
    public let verdicts: TemporaryVerdicts
    public let notifier: any UserNotifying
    /// Opens what a clicked notification is about.
    private(set) var notifications: NotificationRouter?
    public let ruleActions: RuleActionDispatcher
    public let updates: UpdateModel
    public let backup: BackupController
    public let programAccess: ProgramAccessModel
    public let policyFile: PolicyFileModel
    public let dns: DNSDashboardModel
    /// One row per program and server, read from the service's list (`DestinationLog.refresh`). The service records it while `recordHistory` is on.
    public let destinations: DestinationLog
    public let lists: ListDownloader
    public let hotKeys: HotKeyCoordinator
    public let navigator: Navigator
    public let controls: QuickControls
    /// Takes back what the person did to rules, lists and profiles.
    public let history: ChangeHistory
    public let dnsTest: DNSTestRunner
    /// Hands changed DNS settings to the running DNS proxy.
    public let dnsSettings: DNSSettingsFollower
    public let lifecycle: AppLifecycle
    public let monitorActions: MonitorActions
    public let rulesScreen: RulesScreenModel
    public let destinationsScreen: DestinationsScreenModel
    public let appsScreen: AppsScreenModel
    public let home: HomeModel
    public let menuBar: MenuBarModel
    private let spokenNews: SpokenNews
    public let rest: BackgroundRest
    let listFailures: ListFailureNotices
    /// The copy of the app before this one saw the connections up to here, with their notifications and sounds; nil without one.
    var connectionsSeenUntil: Date?

    public init(ports: AppPorts) {
        clock = ports.clock
        let store = RuleStore(persistence: ports.persistence, clock: clock)
        self.store = store
        alerts = AlertCoordinator(clock: clock)
        monitor = MonitorScreenModel(clock: clock)
        service = ServiceConnection(clock: clock)
        dns = DNSDashboardModel(clock: clock)
        destinations = DestinationLog(clock: clock, leftoverFile: ports.destinationLogURL, fileSystem: ports.fileSystem)
        profiles = ProfileController(store: store)
        network = NetworkFollower(store: store, profiles: profiles, notifier: ports.notifier)
        focus = FocusFollower(store: store, alerts: alerts, clock: clock)
        activation = ActivationModel(activator: ports.activator)
        activation.clock = clock
        activation.eraser = UninstallEraser(
            history: HistoryEraser(mirror: store.mirror, destinations: destinations, dns: dns), traces: ports.traces)
        dnsSettings = DNSSettingsFollower(activation: activation, clock: clock, hasServiceSettings: { [store] in store.isRemote })
        simulation = Simulation(store: store)
        verdicts = TemporaryVerdicts(store: store)
        notifier = ports.notifier
        ruleActions = RuleActionDispatcher(store: store, notifier: ports.notifier)
        hotKeys = HotKeyCoordinator(registrar: ports.hotKeyRegistrar)
        updates = UpdateModel(store: store, updater: ports.updater)
        backup = BackupController(store: store, authorizer: ports.adminAuthorizer, vault: ports.backupVault, clock: clock)
        programAccess = ProgramAccessModel(settings: store.settingsStore, mirror: store.mirror, authorizer: ports.accessAuthorizer, clock: clock)
        policyFile = PolicyFileModel(mirror: store.mirror, feed: monitor.feed)
        lists = ListDownloader(fetcher: ports.fetcher)
        navigator = Navigator(monitor: monitor, repository: store.repository)
        controls = QuickControls(store: store, profiles: profiles, clock: clock)
        dnsTest = DNSTestRunner(store: store, lookup: ports.nameLookup, clock: clock)
        history = ChangeHistory(repository: store.repository, clock: clock)
        history.speak = { SpokenNews.say($0) }
        appsScreen = AppsScreenModel(
            log: destinations, repository: store.repository, settings: store.settingsStore, monitor: monitor, clock: clock)
        monitorActions = MonitorActions(
            verdicts: verdicts, monitor: monitor, repository: store.repository, history: history, apps: appsScreen)
        rulesScreen = RulesScreenModel(
            repository: store.repository, settings: store.settingsStore, currentUserID: getuid())
        rulesScreen.seenPrograms = { [destinations] in
            await destinations.load()
            return destinations.programs
        }
        destinationsScreen = DestinationsScreenModel(
            log: destinations, repository: store.repository, settings: store.settingsStore, monitor: monitor, navigator: navigator,
            history: history, clock: clock)
        home = HomeModel(
            controls: controls, log: destinations, repository: store.repository, monitor: monitor, alerts: alerts, mirror: store.mirror, network: network)
        spokenNews = SpokenNews { [alerts, home, network] in
            [alerts.spokenAnswer, network.naming(alerts.spokenQuestion), SpokenNews.Item(key: home.headline, text: home.headline)]
        }
        lifecycle = AppLifecycle(
            clock: clock, store: store, alerts: alerts, updates: updates, service: service, activation: activation,
            hotKeys: hotKeys, navigator: navigator, controls: controls, dnsSettings: dnsSettings)
        rest = BackgroundRest(
            process: ports.process, notes: RenewalNoteFile(url: ports.renewalNoteURL, fileSystem: ports.fileSystem), clock: clock,
            predecessor: RenewalArgument.predecessor(in: ports.arguments), switches: ports.switches)
        menuBar = MenuBarModel(
            controls: controls, alerts: alerts, monitor: monitor, home: home, repository: store.repository, settings: store.settingsStore,
            isInCharge: { [rest] in rest.isInCharge })
        listFailures = ListFailureNotices(repository: store.repository, settings: store.settingsStore, notifier: ports.notifier)
        navigator.trail.read = { [weak self] in self?.pages ?? PageMemory() }
        navigator.trail.put = { [weak self] in self?.pages = $0 }
        wireConfiguration()
        wireAlerts()
        wireNotifications()
        wireMonitor()
        wireService()
        wireRest()
    }

    /// The app has launched: runs the lifecycle, with the demonstration content when a development build is asked for it (OPENCONNECTION_DEMO=1).
    /// `atLogin`: macOS opened the app when the person logged in, so no window is shown.
    public func launch(switches: DevelopmentSwitches = .current, atLogin: Bool = false) {
        lifecycle.launch(switches: switches, atLogin: atLogin) {
            #if OPENCONNECTION_DEVELOPMENT
                Task { await Demo.populate(self) }
            #endif
        }
        spokenNews.start()
    }

    private func wireConfiguration() {
        store.onPromptsChanged = { [alerts] in Task { await alerts.refresh() } }
        store.onActiveProfileChange = { [activation] in activation.activeProfileDidChange($0) }
        store.mirror.onStrictBeforeService = { [history, store] in history.use(.strict, in: store.repository) }
        store.mirror.onAnswer = { [alerts, controls, history, store] problem in
            controls.serviceAnswered(problem)
            guard let problem else {
                // An earlier batch can be taken while the one that stops the asking is still to go.
                if store.mirror.pendingOps.isEmpty { alerts.changesTaken() }
                return
            }
            history.say(problem)
            // Only once the rules are read again: until then the mode still says not to ask, and a late question would go for good.
            Task {
                await store.mirror.flushRemote()
                alerts.changeRefused()
            }
        }
        store.mirror.status.onVerification = { [activation, controls] in activation.hear(silent: controls.protection.silentPart) }
        store.mirror.status.onNetworkStatus = { [network] in network.follow($0) }
        activation.waitForAnswer = { [weak self] component in await self?.waitForAnswer(of: component) }
        controls.isSetUp = { [activation] in activation.isSetUp }
        activation.onSetUp = { [controls] in controls.beginStart() }
        controls.whyProxyIsOff = { [activation] in
            if case .unavailable(let reason) = activation.state(.dnsProxy) { reason } else { nil }
        }
        controls.filterRuns = { [activation] in activation.state(.filterExtension).isActive }
        activation.onRefusal = { [controls, history] in
            controls.notice = $0
            history.say($0)
        }
        controls.switchFilterOff = { [activation] in await activation.deactivate(.filterExtension) }
        store.settingsStore.onDNSChange = { [dnsSettings] in dnsSettings.settingsMayHaveChanged() }
        history.onChange = { [alerts] in alerts.rulesChanged() }
        verdicts.loginSessionID = { [service] in service.authenticated ? service.sessionID : "sim-session" }
    }

    private func wireNotifications() {
        notifications = NotificationRouter(navigator: navigator, alerts: alerts, destinations: destinationsScreen, notifier: notifier)
        store.settingsStore.readsNotificationsRefused = { [notifier] in await notifier.isRefused() }
    }

    private func wireAlerts() {
        alerts.context.source = router
        alerts.context.notifier = notifier
        alerts.context.authoring = store.repository
        alerts.context.recording = { [history] name, change in try history.perform(name, change) }
        alerts.context.notificationsEnabled = { [store] kind in
            let n = store.settings.notifications
            switch kind {
            case .connectionAlert: return true
            case .alertTimeout: return n.alertTimeout
            case .profileSwitch: return n.profileSwitching
            case .subscription: return n.listFailures
            case .ruleNotification: return n.enableShowNotificationRules
            }
        }
        alerts.context.appIsActive = { NSApplication.shared.isActive }
        alerts.context.newNetworkPending = { [network] in network.question != nil }
        alerts.context.settings = { [store] in store.settings.alert }
        alerts.context.programsMayAnswer = { [store] in store.settings.security.allowProgramAnswers }
        alerts.context.activeProfileID = { [store] in store.activeProfileID }
        alerts.context.sessionUserID = { [service] in service.userID ?? getuid() }
        alerts.context.markNewRulesUnapproved = { [store] in store.settings.advanced.markNewRulesUnapproved }
        alerts.context.stillAsked = { [store] in store.stillAsked($0, after: $1) }
        alerts.context.settled = { [store] in store.settled($0, by: $1) }
        alerts.onAnswered = { [store, alerts] _, _, _ in
            guard store.isRemote else { return }
            Task {
                await store.poll()
                alerts.rulesChanged()
            }
        }
    }

    private func wireMonitor() {
        monitor.feed.readPreferences = { [store] in store.settings.monitor }
        monitor.writePreferences = { [store] in store.settings.monitor = $0 }
        #if OPENCONNECTION_DEVELOPMENT
            monitor.loadDemoHistory = { [weak self] in
                guard let self else { return }
                await DemoHistory.install(in: self)
            }
        #endif
        monitor.feed.showsRate = { [store] in store.settings.controlCenter.showsRate }
        destinations.source = { [monitor] in monitor.feed.trafficSource }
        monitor.feed.onConnections = { [weak self, destinations, ruleActions] list in
            // The service records the places; this only reads its list again, at most once a minute, and only while someone can see it.
            if self?.needsDestinations == true { Task { await destinations.refreshIfDue() } }
            let seen = self?.connectionsSeenUntil ?? .distantPast
            for c in list where c.firstSeen >= seen {
                ruleActions.connectionSeen(
                    id: c.id, ruleID: c.ruleID, process: c.processName, host: c.displayHost, outcome: c.outcome.rawValue,
                    isIncoming: c.direction == .incoming)
            }
        }
        monitor.feed.seenPrograms.onChange = { [store] programs in
            store.repository.seenPrograms = Dictionary(programs.map { ($0.identity.path, $0) }, uniquingKeysWith: { $1 })
        }
        monitor.feed.listedRules = { [store] in store.repository.listedRules }
        monitor.feed.onRuleUse = { [store] used in for (id, date) in used { store.recordUse(ruleID: id, at: date) } }
        dns.includeOtherUsers = { [monitor] in monitor.userScope == .all }
    }

    /// Every two seconds while a view shows live numbers or a question is open. Otherwise the service's pushes bring the news (questions,
    /// changed rules), and the poll is the safety net and the red shield's source, at the pace of the idle refresh. The speed in the menu bar
    /// changes every ten seconds and is read twice as often.
    var pollInterval: TimeInterval {
        guard store.mirror.pushActive, monitor.feed.watchers == 0, alerts.queue.pending.isEmpty else { return 2 }
        return store.settings.controlCenter.showsRate ? MonitorFeed.rateInterval : monitor.feed.idleFullRefresh
    }

    /// A part that was just started needs a few seconds until it answers. Gives up after `answerTime`.
    private func waitForAnswer(of component: ActivationComponent) async {
        let end = clock.uptime() + Self.answerTime
        while clock.uptime() < end {
            service.pollSoon()
            guard (try? await clock.sleep(for: 1)) != nil else { return }
            if controls.protection.silentPart != component { return }
        }
    }
    private static let answerTime: TimeInterval = 20

    private func wireService() {
        dnsTest.source = { [dns] in dns.source }
        service.onSilence = { [activation] in await activation.repairService() }
        service.onClient = { [weak self] client in
            guard let self else { return }
            self.router.setService(client)
            self.monitor.feed.trafficSource = client
            self.monitor.geo.source = client
            self.dns.source = client
            if let client {
                Task {
                    if self.needsDestinations { await self.destinations.refresh() }
                    await self.store.attach(client)
                    await self.focus.attached()
                    self.dnsSettings.settingsMayHaveChanged()
                    // The service may have started just now, and the filter finds it a little later.
                    if self.controls.protection.isBroken || self.controls.isReturning { self.controls.beginStart() }
                    self.lifecycle.installBuiltInBlocklistsOnce()
                    await self.lifecycle.addWantedAdList()
                }
            } else {
                if self.store.isRemote { self.controls.serviceLeft() }
                // A drop that is being retried keeps the service's snapshot read-only. Anything else returns to the local file.
                if self.service.reconnecting { self.store.suspendRemote() } else { self.store.detach() }
            }
        }
        controls.expectsService = { [service, activation] in service.configured && activation.mayHaveService }
        monitor.feed.onWatch = { [service] in service.pollSoon() }
        service.pollInterval = { [weak self] in self?.pollInterval ?? 2 }
        service.onPoll = { [alerts, monitor, store, listFailures] asked in
            alerts.take(asked)
            if monitor.feed.scheduledRefreshIsDue() { await monitor.refresh(background: true) }
            await store.poll()
            listFailures.check(store.mirror.status.subscriptions)
        }
    }
}
