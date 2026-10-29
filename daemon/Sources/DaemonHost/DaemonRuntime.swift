import Clocks
import ConnectionHistory
import CryptoKit
import FileSystemPort
import Foundation
import GeoLookup
import GroupMembershipPort
import HTTPTransport
import PolicyCore
import PolicyService
import PolicyWire
import ProcessIdentityBoundary
import SubscriptionUpdater
import TrafficStats

/// Injectable I/O boundary for orderly archive checkpoints. Production uses the encrypted store.
public protocol HistoryCheckpointWriter: Sendable {
    func save(history: ConnectionHistoryStore, to url: URL, using key: SymmetricKey) async throws
}
public struct EncryptedHistoryCheckpointWriter: HistoryCheckpointWriter {
    public init() {}
    public func save(history: ConnectionHistoryStore, to url: URL, using key: SymmetricKey) async throws {
        try await history.saveEncrypted(to: url, using: key)
    }
}

public struct HostStatus: Sendable {
    public let configurationRevision: UInt64
    public let activeProfileID: String?
    public let listenersActive: Bool
    public let stoppingOrStopped: Bool
    /// Health of the traffic statistics store: "ok", "rollback-detected" or "unavailable". The firewall keeps running
    /// when it is not "ok"; statistics stop being recorded and answered.
    public let statistics: TrafficStoreStatus
    /// Geolocation database: nil when switched off; otherwise the installed dataset, the last good one and the last update attempt.
    public let geo: GeoState?
}

/// Replaces the Mach-service listeners and settings-derived pins, so the whole host can be exercised in-process
/// with anonymous listeners. Production never passes this.
public struct ListenerOverride: @unchecked Sendable {
    public var agent: NSXPCListener
    public var provider: NSXPCListener
    public var agentPin: PeerCodePin
    public var providerPin: PeerCodePin
    public var lifecycle: NSXPCListener?
    public var lifecyclePin: PeerCodePin?
    public init(
        agent: NSXPCListener, provider: NSXPCListener, agentPin: PeerCodePin, providerPin: PeerCodePin, lifecycle: NSXPCListener? = nil,
        lifecyclePin: PeerCodePin? = nil
    ) {
        self.agent = agent
        self.provider = provider
        self.agentPin = agentPin
        self.providerPin = providerPin
        self.lifecycle = lifecycle
        self.lifecyclePin = lifecyclePin
    }
}

/// The host's ports and seams. The process's composition root (`main.swift`) builds the five live adapters once and passes them here;
/// tests pass fakes. `prepare` builds every collaborator on these and passes them explicitly: no constructor on the host's path falls back
/// to a live default of its own.
public struct HostEnvironment: Sendable {
    /// The one clock: prompt deadlines, rule lifetimes, schedules, timestamps and every timeout or delay of the host.
    public var clock: any WallClock
    /// Every file the host itself reads, checks or writes (the storage boundary, the stores of history, statistics, subscriptions and
    /// geolocation, and the geolocation download).
    public var fileSystem: any FileSystem
    /// The one HTTPS transport, for the online lists and the geolocation download. Requests carry no user agent of their own unless the
    /// caller sets one (the geolocation download does), so the transport's is the online lists'.
    public var transport: any HTTPTransport
    /// The Security boundary behind every decision about who a process is.
    public var codeSigning: any CodeSigningInspecting
    /// Who is in the macOS `admin` group: the configuration writers when the settings list no `configurationWriterUserIDs`.
    public var groupMembership: any GroupMembership
    /// The online-list fetcher. Default: `HTTPSFetcher` over `transport`.
    public var fetcher: (any SubscriptionFetching)?
    /// Network discovery seams. Default: `NWPathMonitor` and CoreWLAN.
    public var networkSource: (any NetworkPathSource)?
    public var wifiNames: (any WiFiNetworkNaming)?
    /// Decides whether a prompt's process has ended. Default: the audit-token check.
    public var liveness: (any ProcessLivenessChecking)?
    /// Anti-rollback counter for the statistics. Default: from the daemon settings (outside the directory when configured).
    public var generationCounter: (any GenerationCounterStore)?
    /// Decides whether a client runs under a terminal or a scripting host. Default: the process-ancestry check.
    public var originClassifier: (any ClientOriginClassifying)?
    /// Called after a successful key rotation with the new configuration key identifier, to record it in the daemon's own settings file
    /// (the production entry point does). If it throws, the service rolls the rotation back.
    public var persistConfigurationKey: (@Sendable (String) async throws -> Void)?
    /// Downloader for the geolocation database. Default: `HTTPGeoDownloader` over `transport`, from the DB-IP download host only.
    public var geoDownloader: (any GeoDownloading)?
    /// Delay before the first geolocation check after start, and the gap between checks (seconds). Defaults: 120 s and 6 h.
    public var geoStartDelay: TimeInterval?
    public var geoCheckInterval: TimeInterval?
    /// Geolocation update limits; tests lower the plausibility floors.
    public var geoPolicy: GeoUpdatePolicy?
    public init(
        clock: any WallClock, fileSystem: any FileSystem, transport: any HTTPTransport, codeSigning: any CodeSigningInspecting,
        groupMembership: any GroupMembership, fetcher: (any SubscriptionFetching)? = nil,
        networkSource: (any NetworkPathSource)? = nil, wifiNames: (any WiFiNetworkNaming)? = nil, liveness: (any ProcessLivenessChecking)? = nil,
        generationCounter: (any GenerationCounterStore)? = nil, originClassifier: (any ClientOriginClassifying)? = nil,
        persistConfigurationKey: (@Sendable (String) async throws -> Void)? = nil,
        geoDownloader: (any GeoDownloading)? = nil, geoStartDelay: TimeInterval? = nil,
        geoCheckInterval: TimeInterval? = nil, geoPolicy: GeoUpdatePolicy? = nil
    ) {
        self.fileSystem = fileSystem
        self.transport = transport
        self.codeSigning = codeSigning
        self.groupMembership = groupMembership
        self.geoDownloader = geoDownloader
        self.geoStartDelay = geoStartDelay
        self.geoCheckInterval = geoCheckInterval
        self.geoPolicy = geoPolicy
        self.persistConfigurationKey = persistConfigurationKey
        self.clock = clock
        self.fetcher = fetcher
        self.networkSource = networkSource
        self.wifiNames = wifiNames
        self.liveness = liveness
        self.generationCounter = generationCounter
        self.originClassifier = originClassifier
    }
}

/// Original host composition. Creating this value does not register launchd jobs or activate filtering.
public actor DaemonRuntime {
    private let settings: DaemonSettings
    /// The live policy coordinator, for in-process composition and tests.
    public nonisolated let policy: PolicyCoordinator
    private var coordinator: PolicyCoordinator { policy }
    private let history: ConnectionHistoryStore
    private let historyKey: SymmetricKey
    public nonisolated let configuration: ConfigurationService
    public nonisolated let traffic: TrafficStatsHub
    public nonisolated let subscriptions: SubscriptionScheduler?
    public nonisolated let subscriptionUpdater: SubscriptionUpdater?
    public nonisolated let subscriptionManager: SubscriptionManager?
    public nonisolated let changes: ServiceChangeHub
    public nonisolated let discovery: NetworkDiscovery?
    /// DNS dashboard and log buffer (memory only), fed by the DNS proxy through the provider role.
    public nonisolated let dnsTelemetry: DNSTelemetryHub
    /// The loaded geolocation database, nil when geolocation is switched off.
    public nonisolated let geo: GeoDatabaseProvider?
    public nonisolated let geoStore: GeoDatabaseStore?
    public nonisolated let geoUpdates: GeoUpdateScheduler?
    private let environment: HostEnvironment
    private let boundary: LocalStorageBoundary
    private let identity: ProcessIdentityResolver
    private let flowResolver: TrustedFlowResolver
    private var agentListener: AuthenticatedAgentListener?
    private var providerListener: AuthenticatedProviderListener?
    private var lifecycleListener: AuthenticatedLifecycleListener?
    /// Process exec/exit events from the Endpoint Security extension (empty until that extension reports).
    public nonisolated let lifecycle: ProcessLifecycleTracker
    private var maintenance: Task<Void, Never>?
    private var ticker: ServiceTicker?
    private var stopped = false
    private var finalCheckpointSaved = false
    private let checkpointWriter: any HistoryCheckpointWriter
    private var activeCheckpoints = 0
    private var checkpointWaiters: [CheckedContinuation<Void, Never>] = []
    private var shutdown: (id: UUID, task: Task<Void, any Error>)?
    private init(
        settings: DaemonSettings, coordinator: PolicyCoordinator, history: ConnectionHistoryStore, historyKey: SymmetricKey,
        configuration: ConfigurationService,
        traffic: TrafficStatsHub, subscriptions: SubscriptionScheduler?, updater: SubscriptionUpdater?, manager: SubscriptionManager?,
        changes: ServiceChangeHub,
        discovery: NetworkDiscovery?, environment: HostEnvironment, checkpointWriter: any HistoryCheckpointWriter, lifecycle: ProcessLifecycleTracker,
        dnsTelemetry: DNSTelemetryHub, geo: GeoDatabaseProvider?, geoStore: GeoDatabaseStore?, geoUpdates: GeoUpdateScheduler?,
        boundary: LocalStorageBoundary, identity: ProcessIdentityResolver, flowResolver: TrustedFlowResolver
    ) {
        self.boundary = boundary
        self.identity = identity
        self.flowResolver = flowResolver
        self.dnsTelemetry = dnsTelemetry
        self.geo = geo
        self.geoStore = geoStore
        self.geoUpdates = geoUpdates
        self.lifecycle = lifecycle
        self.settings = settings
        self.policy = coordinator
        self.history = history
        self.historyKey = historyKey
        self.configuration = configuration
        self.traffic = traffic
        self.subscriptions = subscriptions
        self.subscriptionUpdater = updater
        self.subscriptionManager = manager
        self.changes = changes
        self.discovery = discovery
        self.environment = environment
        self.checkpointWriter = checkpointWriter
    }
    public static func prepare(
        settings: DaemonSettings, keys: any ConfigurationKeyProvider, checkpointWriter: any HistoryCheckpointWriter = EncryptedHistoryCheckpointWriter(),
        environment: HostEnvironment
    ) async throws -> DaemonRuntime {
        try settings.validate()
        let clock = environment.clock
        let fileSystem = environment.fileSystem
        let boundary = LocalStorageBoundary(fileSystem: fileSystem)
        // Who a process is: one resolver on the code-signing port and the clock, shared by the flow, DNS and identity-guard paths.
        let identity = ProcessIdentityResolver(inspector: environment.codeSigning, clock: clock)
        let flowResolver = TrustedFlowResolver(identity: identity, responsible: .kernel(resolver: identity))
        let signatureLiveness = AuditTokenLiveness(codeSigning: environment.codeSigning)
        let configURL = URL(fileURLWithPath: settings.configurationPath)
        let historyURL = URL(fileURLWithPath: settings.historyPath)
        let settingsURL = URL(fileURLWithPath: settings.resolvedSettingsPath)
        let trafficURL = URL(fileURLWithPath: settings.resolvedTrafficStatsPath)
        let subscriptionsURL = URL(fileURLWithPath: settings.resolvedSubscriptionsPath)
        let stateURL = URL(fileURLWithPath: settings.resolvedStatePath)
        try boundary.validateFile(configURL, required: true)
        try boundary.validateFile(stateURL, required: false)
        if let counter = settings.generationCounterPath { try boundary.validateFile(URL(fileURLWithPath: counter), required: false) }
        try boundary.validateFile(historyURL, required: false)
        try boundary.validateFile(settingsURL, required: false)
        try boundary.validateDirectory(trafficURL)
        try boundary.validateDirectory(subscriptionsURL)
        let store = EncryptedConfigurationStore(url: configURL, keys: keys)
        guard let stored = try await store.load() else { throw DaemonHostError.configurationMissing }
        guard stored.keyIdentifier == settings.resolvedConfigurationKeyIdentifier else {
            throw DaemonHostError.invalidSettings("Configuration key identifier differs from explicit daemon settings")
        }
        try stored.configuration.validate()
        let policy = try effectivePolicy(configuration: stored.configuration, activeProfileID: settings.activeProfileID)
        let master = try keys.key(for: settings.keyIdentifier)
        let key = try HistoryKeyDerivation.derive(master: master, keyIdentifier: settings.keyIdentifier)
        let trafficKey = try TrafficKeyDerivation.derive(master: master, keyIdentifier: settings.keyIdentifier)
        // A statistics store that is rolled back or damaged does not stop the host: the hub reports it (HostStatus.statistics).
        let hub = try TrafficStatsHub(
            directory: trafficURL, key: trafficKey, clock: clock, fileSystem: fileSystem,
            generationProtection: GenerationProtectionFactory.make(
                settings: settings, key: trafficKey, override: environment.generationCounter, fileSystem: fileSystem))
        let changes = ServiceChangeHub()
        // Exit events from the Endpoint Security extension settle "ended" without a SecCode lookup; everything else falls back to it.
        let lifecycle = ProcessLifecycleTracker(clock: clock)
        let liveness = LifecycleBackedLiveness(tracker: lifecycle, fallback: environment.liveness ?? signatureLiveness)
        let configurationKeyID = settings.resolvedConfigurationKeyIdentifier
        var identityGuard: ApplicationIdentityGuard?
        if settings.applicationChangeProtection ?? true {
            let requirementsURL = URL(fileURLWithPath: settings.resolvedCodeRequirementsPath)
            try boundary.validateFile(requirementsURL, required: false)
            let file = EncryptedSettingsStore(
                url: requirementsURL, keys: keys, keyIdentifier: configurationKeyID, format: CodeRequirementStore.format,
                maximumBytes: CodeRequirementStore.maximumFileBytes)
            identityGuard = ApplicationIdentityGuard(store: try await CodeRequirementStore(file: file), codeSigning: environment.codeSigning, clock: clock)
        }
        let coordinator = try PolicyCoordinator(
            policy: policy, clock: clock, observer: hub, liveness: liveness, changes: changes, identityGuard: identityGuard,
            appleVerifier: AuditTokenAppleVerifier(checker: CodeSignatureChecker(inspector: environment.codeSigning, clock: clock), clock: clock),
            ancestry: KernelProcessAncestry(liveness: signatureLiveness),
            blockAllExemptions: .openConnection(
                agentTeam: settings.agentTeam, agentBundleIdentifiers: settings.agentBundleIdentifiers, providerTeam: settings.providerTeam,
                providerBundleIdentifier: settings.providerBundleIdentifier))
        let configuration = try await ConfigurationService(
            store: store, settingsStore: EncryptedSettingsStore(url: settingsURL, keys: keys, keyIdentifier: configurationKeyID),
            keyIdentifier: configurationKeyID, loaded: stored, activeProfileID: settings.activeProfileID, coordinator: coordinator, traffic: hub,
            stateStore: EncryptedSettingsStore(url: stateURL, keys: keys, keyIdentifier: configurationKeyID, format: EncryptedSettingsStore.stateFormat),
            changes: changes)
        if let persist = environment.persistConfigurationKey { await configuration.setKeyRotationHandler(persist) }
        changes.setStateProvider { principal in
            let summary = await configuration.summary()
            return ChangeState(
                revisions: summary.revisions, activeProfileID: summary.activeProfileID,
                pendingPromptCount: await coordinator.pendingPromptCount(for: principal),
                filterMismatchCount: configuration.filterVerifier.mismatchCount)
        }
        var discovery: NetworkDiscovery?
        if settings.networkDiscoveryEnabled ?? true {
            discovery = NetworkDiscovery(
                source: environment.networkSource ?? SystemNetworkPathSource(), wifi: environment.wifiNames ?? CoreWLANNames(), configuration: configuration,
                clock: clock)
        }
        let history: ConnectionHistoryStore
        if fileSystem.exists(historyURL) {
            history = try ConnectionHistoryStore.loadEncrypted(from: historyURL, using: key, clock: clock, fileSystem: fileSystem)
        } else {
            history = try ConnectionHistoryStore(clock: clock, fileSystem: fileSystem)
        }
        var scheduler: SubscriptionScheduler?
        var updater: SubscriptionUpdater?
        var manager: SubscriptionManager?
        if settings.subscriptionsEnabled ?? true {
            try fileSystem.createDirectory(subscriptionsURL, mode: 0o700)
            let subscriptionStore = try SubscriptionStore(directory: subscriptionsURL, fileSystem: fileSystem)
            let made = SubscriptionUpdater(
                store: subscriptionStore, fetcher: environment.fetcher ?? HTTPSFetcher(transport: environment.transport), clock: clock,
                lsrulesParser: LSRulesParsers.policyCore)
            updater = made
            let made2 = SubscriptionScheduler(updater: made, store: subscriptionStore, configuration: configuration, clock: clock)
            scheduler = made2
            await made2.setChangeHandler { changes.publish(.subscriptions) }
            manager = SubscriptionManager(updater: made, store: subscriptionStore, scheduler: made2, configuration: configuration, changes: changes)
        }
        // DNS dashboard and log: memory only; other users' entries follow the same setting as the connection list.
        let dnsTelemetry = DNSTelemetryHub(clock: clock)
        dnsTelemetry.setOthersHiddenProvider { await configuration.enforcedSettings().hideConnectionsFromOtherUsers }
        // Geolocation for the world map: a database the daemon owns, seeded from the one shipped with the app. It is
        // updated from the DB-IP download host only when `geoUpdatesEnabled` is set: by default nothing leaves the Mac.
        var geoProvider: GeoDatabaseProvider?
        var geoStore: GeoDatabaseStore?
        var geoScheduler: GeoUpdateScheduler?
        if settings.geoEnabled ?? true {
            let geoURL = URL(fileURLWithPath: settings.resolvedGeoPath)
            try boundary.validateDirectory(geoURL)
            let store = try GeoDatabaseStore(
                directory: geoURL, seed: settings.geoSeedPath.map { URL(fileURLWithPath: $0) }, clock: clock, fileSystem: fileSystem)
            let provider = GeoDatabaseProvider(store: store)
            geoStore = store
            geoProvider = provider
            await hub.setGeoProvider(provider.hasDatabase ? provider : nil)
            if settings.geoUpdatesEnabled ?? false {
                let updater = GeoDatabaseUpdater(
                    store: store, downloader: environment.geoDownloader ?? HTTPGeoDownloader(transport: environment.transport, fileSystem: fileSystem),
                    clock: clock, policy: environment.geoPolicy ?? GeoUpdatePolicy())
                let made = GeoUpdateScheduler(
                    updater: updater, provider: provider, clock: clock, startDelay: environment.geoStartDelay ?? 120,
                    checkInterval: environment.geoCheckInterval ?? 6 * 3600)
                await made.setInstalledHandler { await hub.setGeoProvider(provider) }
                geoScheduler = made
            }
        }
        return DaemonRuntime(
            settings: settings, coordinator: coordinator, history: history, historyKey: key, configuration: configuration, traffic: hub,
            subscriptions: scheduler, updater: updater, manager: manager, changes: changes, discovery: discovery, environment: environment,
            checkpointWriter: checkpointWriter, lifecycle: lifecycle, dnsTelemetry: dnsTelemetry, geo: geoProvider, geoStore: geoStore,
            geoUpdates: geoScheduler, boundary: boundary, identity: identity, flowResolver: flowResolver)
    }
    /// Host-selected profile is the starting point; the agent can switch it at run time with `setActiveProfile`.
    /// Service flows do not yet carry profile IDs, so this projection admits only selected rules.
    public static func effectivePolicy(configuration: Configuration, activeProfileID: String?) throws -> Policy {
        try ConfigurationProjection.effectivePolicy(configuration: configuration, activeProfileID: activeProfileID)
    }
    public func status() async -> HostStatus {
        let snapshot = await configuration.snapshot(includeBlocklistRules: false)
        return HostStatus(
            configurationRevision: snapshot.revision, activeProfileID: snapshot.activeProfileID,
            listenersActive: agentListener != nil && providerListener != nil, stoppingOrStopped: stopped,
            statistics: await traffic.status(), geo: geoStore?.state())
    }
    public func start(listeners override: ListenerOverride? = nil) async throws {
        guard !stopped, providerListener == nil, agentListener == nil else { throw DaemonHostError.lifecycle("Daemon already started or stopped") }
        let providerSource = override?.provider ?? NSXPCListener(machServiceName: settings.providerMachService)
        let agentSource = override?.agent ?? NSXPCListener(machServiceName: settings.agentMachService)
        let providerPin = try override?.providerPin ?? .developer(team: settings.providerTeam, bundleIdentifier: settings.providerBundleIdentifier)
        let agentPin = try override?.agentPin ?? .developer(team: settings.agentTeam, bundleIdentifiers: settings.agentBundleIdentifiers)
        let clock = environment.clock
        let provider = AuthenticatedProviderListener(
            listener: providerSource, pin: providerPin, coordinator: coordinator, history: history, flowResolver: flowResolver,
            dns: DNSAttributionService.makeDefault(identity: identity, clock: clock), traffic: traffic, verifier: configuration.filterVerifier,
            dnsTelemetry: dnsTelemetry, processResolver: AuditDNSProcessResolver(identity: identity, clock: clock),
            proxySettings: { [configuration] in await configuration.dnsProxySettings() },
            dnsBlockingEnabled: { [configuration] in await configuration.enforcedSettings().dnsBlocking },
            failMode: { [configuration] in await configuration.enforcedSettings().filterFailMode },
            queryIdentity: TrustedDNSQueryIdentityResolver(resolver: flowResolver, clock: clock))
        let agent = AuthenticatedAgentListener(
            listener: agentSource, pin: agentPin, coordinator: coordinator, history: history, configuration: configuration, traffic: traffic,
            writers: ConfigurationWriters(listed: settings.configurationWriterUserIDs, membership: environment.groupMembership),
            subscriptions: subscriptionManager, changes: changes,
            originClassifier: environment.originClassifier ?? ProcessAncestryClassifier(), dnsTelemetry: dnsTelemetry)
        providerListener = provider
        agentListener = agent
        provider.activate()
        agent.activate()
        Log.notice(.ipc, "Listeners active (provider, agent)\(settings.lifecycleMachService == nil ? "" : ", lifecycle")")
        if let service = settings.lifecycleMachService, let team = settings.lifecycleTeam, let bundle = settings.lifecycleBundleIdentifier {
            // The Endpoint Security extension's own pinned role. A new batch re-checks prompts at once, so a process that just exited cancels now.
            let prompts = coordinator
            let listener = AuthenticatedLifecycleListener(
                listener: override?.lifecycle ?? NSXPCListener(machServiceName: service),
                pin: try override?.lifecyclePin ?? .developer(team: team, bundleIdentifier: bundle),
                tracker: lifecycle, onBatch: { Task { await prompts.refreshProcessLiveness() } })
            lifecycleListener = listener
            listener.activate()
        }
        let interval = TimeInterval(settings.historySaveIntervalSeconds)
        maintenance = Task { [weak self] in
            while !Task.isCancelled {
                do { try await clock.sleep(for: interval) } catch { return }
                guard !Task.isCancelled, let self else { return }
                do { try await self.flushHistory() } catch {
                    FileHandle.standardError.write(Data("OpenConnection: encrypted history checkpoint failed; archive was not replaced.\n".utf8))
                }
            }
        }
        // Prompt deadlines expire on the service clock even when no RPC arrives; batched monitor hides are written too.
        // The same tick looks for prompts whose process has ended, which announces a prompt change to subscribed agents.
        let hub = traffic
        let prompts = coordinator
        let tick = ServiceTicker.expiry(
            of: coordinator, interval: settings.resolvedExpiryInterval, clock: clock,
            also: { _ in
                await hub.settle()
                await prompts.refreshProcessLiveness()
            })
        ticker = tick
        await tick.start()
        if let subscriptions { await subscriptions.start() }
        if let discovery { await discovery.start() }
        if let geoUpdates { await geoUpdates.start() }
    }
    public func flushHistory() async throws {
        guard !stopped else { throw DaemonHostError.lifecycle("Daemon stopped") }
        activeCheckpoints += 1
        defer {
            activeCheckpoints -= 1
            if activeCheckpoints == 0 {
                let ready = checkpointWaiters
                checkpointWaiters.removeAll()
                for continuation in ready { continuation.resume() }
            }
        }
        try await writeHistoryCheckpoint()
    }
    private func writeHistoryCheckpoint() async throws {
        let url = URL(fileURLWithPath: settings.historyPath)
        try boundary.validateFile(url, required: false)
        try await checkpointWriter.save(history: history, to: url, using: historyKey)
    }
    /// Concurrent callers join one shutdown; no final archive may precede listener/I/O drains.
    public func stop() async throws {
        if finalCheckpointSaved { return }
        let request: (id: UUID, task: Task<Void, any Error>)
        if let existing = shutdown {
            request = existing
        } else {
            stopped = true
            maintenance?.cancel()
            maintenance = nil
            request = (UUID(), Task { try await self.completeShutdown() })
            shutdown = request
        }
        do { try await request.task.value } catch {
            // A later retry may save again after an I/O failure. An older waiter cannot clear it.
            if shutdown?.id == request.id { shutdown = nil }
            throw error
        }
    }
    private func completeShutdown() async throws {
        Log.notice(.ipc, "Shutting down listeners")
        // Schedulers first so nothing starts a new update or expiry while the listeners drain.
        await ticker?.stop()
        ticker = nil
        await discovery?.stop()
        await subscriptions?.stop()
        await geoUpdates?.stop()
        lifecycleListener?.invalidate()
        lifecycleListener = nil
        await providerListener?.stop()
        await agentListener?.stop()
        providerListener = nil
        agentListener = nil
        await coordinator.stop()
        await traffic.settle()
        if activeCheckpoints > 0 {
            await withCheckedContinuation { checkpointWaiters.append($0) }
        }
        try await writeHistoryCheckpoint()
        finalCheckpointSaved = true
    }
}
