import Foundation
import GeoLookup
import PolicyCore
import PolicyService
import PolicyWire
import ProcessIdentityBoundary
import SubscriptionUpdater
import TrafficStats

/// The policy host. `prepare` builds it in three stages (`HostPreflight`, `HostFeatures`, `HostWiring`) and creates no listener, registers no
/// launchd job and activates no filtering; `start` activates the listeners and the services, `stop` drains them and writes what the
/// statistics hold queued. The optional parts of the host are `HostService`s registered by their `HostFeature`s; this type names none of them.
public actor DaemonRuntime {
    private let settings: DaemonSettings
    private let core: HostCore
    private let services: HostServices
    private let environment: HostEnvironment
    private var phase = HostPhase.prepared
    private var listeners: HostListeners?
    private let hangWatch: HangWatch?

    /// The live policy coordinator, for in-process composition and tests.
    public nonisolated var policy: PolicyCoordinator { core.coordinator }
    public nonisolated var configuration: ConfigurationService { core.configuration }
    public nonisolated var traffic: TrafficStatsHub { core.traffic }
    public nonisolated var changes: ServiceChangeHub { core.changes }
    /// DNS dashboard and log buffer (memory only), fed by the DNS proxy through the provider role.
    public nonisolated var dnsTelemetry: DNSTelemetryHub { core.dnsTelemetry }
    /// Whether the owner wants the data gone with the service, asked when it ends.
    public nonisolated var removesDataNow: Bool { core.removal.stands }
    /// Process exec/exit events from the Endpoint Security extension (empty until that extension reports).
    public nonisolated var lifecycle: ProcessLifecycleTracker { core.lifecycle }
    public nonisolated var subscriptions: SubscriptionScheduler? { services.part(SubscriptionScheduler.self) }
    public nonisolated var subscriptionUpdater: SubscriptionUpdater? { services.part(SubscriptionUpdater.self) }
    public nonisolated var subscriptionManager: SubscriptionManager? { services.part(SubscriptionManager.self) }
    public nonisolated var discovery: NetworkDiscovery? { services.part(NetworkDiscovery.self) }
    /// The loaded geolocation database, nil when geolocation is switched off.
    public nonisolated var geo: GeoDatabaseProvider? { services.part(GeoDatabaseProvider.self) }
    public nonisolated var geoStore: GeoDatabaseStore? { services.part(GeoDatabaseStore.self) }
    public nonisolated var geoUpdates: GeoUpdateScheduler? { services.part(GeoUpdateScheduler.self) }

    private init(settings: DaemonSettings, parts: HostParts, environment: HostEnvironment) {
        self.settings = settings
        core = parts.core
        services = parts.services
        self.environment = environment
        let coordinator = parts.core.coordinator
        hangWatch = environment.onHang.map { onHang in
            HangWatch(
                timer: QueueHangTimer(), uptime: { [clock = environment.clock] in clock.uptime() },
                ask: { answered in Task { await coordinator.answer(answered) } }, onHang: onHang)
        }
    }

    /// The three stages, then the host: preflight validates and loads, the feature decisions are a pure value of the settings, and wiring
    /// builds the core and registers the services of the features that are on.
    public static func prepare(settings: DaemonSettings, keys: any ConfigurationKeyProvider, environment: HostEnvironment) async throws -> DaemonRuntime {
        try settings.validate()
        let features = HostFeatures(settings: settings)
        let inputs = try await HostPreflight(settings: settings, features: features, environment: environment, keys: keys).run()
        let parts = try await HostWiring(settings: inputs.settings, features: features, environment: environment, keys: keys, inputs: inputs).build()
        return DaemonRuntime(settings: inputs.settings, parts: parts, environment: environment)
    }

    /// Host-selected profile is the starting point; the agent can switch it at run time with `setActiveProfile`.
    /// Service flows do not yet carry profile IDs, so this projection admits only selected rules.
    public static func effectivePolicy(configuration: Configuration, activeProfileID: String?) throws -> Policy {
        try ConfigurationProjection.effectivePolicy(configuration: configuration, activeProfileID: activeProfileID)
    }

    public func status() async -> HostStatus {
        let snapshot = await core.configuration.snapshot(includeBlocklistRules: false)
        return HostStatus(
            configurationRevision: snapshot.revision, activeProfileID: snapshot.activeProfileID, listenersActive: listeners != nil,
            stoppingOrStopped: phase.hasBegunStopping, statistics: await core.traffic.status(), geo: geoStore?.state())
    }

    /// Activates the listeners, then every registered service. A host starts once, and never after a stop.
    public func start(listeners override: ListenerOverride? = nil) async throws {
        guard case .prepared = phase else { throw DaemonHostError.lifecycle("Daemon already started or stopped") }
        let onRequest: (@Sendable () -> Void)? = if let hangWatch { { hangWatch.requestCame() } } else { nil }
        listeners = try HostListeners.activate(
            settings: settings, override: override, core: core, subscriptions: subscriptionManager, environment: environment,
            onRequest: onRequest)
        phase = .running
        await services.startAll()
    }

    /// Writes what the statistics hold queued. Every change is journaled as it is recorded, so there is no archive to save any more; the
    /// `historySaveIntervalSeconds` setting is validated and has no effect.
    public func flushHistory() async throws {
        guard !phase.hasBegunStopping else { throw DaemonHostError.lifecycle("Daemon stopped") }
        await core.traffic.settle(writingHides: true)
    }

    /// Concurrent callers join one shutdown, which drains the services and listeners before the statistics are settled.
    public func stop() async throws {
        if case .stopped = phase { return }
        let request: (id: UUID, task: Task<Void, any Error>)
        if case .stopping(let id, let task) = phase {
            request = (id, task)
        } else {
            request = (UUID(), Task { try await self.completeShutdown() })
            phase = .stopping(id: request.id, task: request.task)
        }
        do { try await request.task.value } catch {
            // A later retry may save again after an I/O failure. An older waiter cannot clear it.
            if case .stopping(let id, _) = phase, id == request.id { phase = .stopFailed }
            throw error
        }
    }

    private func completeShutdown() async throws {
        Log.notice(.ipc, "Shutting down listeners")
        hangWatch?.stop()
        // Services first (the ticker and the schedulers) so nothing starts a new update or expiry while the listeners drain.
        await services.stopAll()
        await listeners?.stop()
        listeners = nil
        await core.coordinator.stop()
        await core.traffic.settle(writingHides: true)
        await core.traffic.saveBuilds()
        core.accessLog.saveAll()
        phase = .stopped
    }
}

extension PolicyCoordinator {
    /// Calls `answered` when the coordinator has a turn free: its sign of life for `HangWatch`. The call has to be made in here: the compiler leaves
    /// the wait for the coordinator out when a function does nothing, and then a stuck one seems to answer.
    func answer(_ answered: @Sendable () -> Void) { answered() }
    #if OPENCONNECTION_DEVELOPMENT
        /// Blocks the coordinator and the thread it is on. For a test in a VM.
        public func hangForGood() { while true { sleep(3600) } }
    #endif
}
