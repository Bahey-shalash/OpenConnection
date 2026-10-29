import Foundation
import GeoLookup
import PolicyCore
import PolicyService
import PolicyWire
import ProcessIdentityBoundary
import SubscriptionUpdater
import TrafficStats

/// The policy host. `prepare` builds it in three stages (`HostPreflight`, `HostFeatures`, `HostWiring`) and creates no listener, registers no
/// launchd job and activates no filtering; `start` activates the listeners and the services, `stop` drains them and saves the history once
/// more. The optional parts of the host are `HostService`s registered by their `HostFeature`s; this type names none of them.
public actor DaemonRuntime {
    private let settings: DaemonSettings
    private let core: HostCore
    private let services: HostServices
    private let checkpointer: HistoryCheckpointer
    private let environment: HostEnvironment
    private var phase = HostPhase.prepared
    private var listeners: HostListeners?

    /// The live policy coordinator, for in-process composition and tests.
    public nonisolated var policy: PolicyCoordinator { core.coordinator }
    public nonisolated var configuration: ConfigurationService { core.configuration }
    public nonisolated var traffic: TrafficStatsHub { core.traffic }
    public nonisolated var changes: ServiceChangeHub { core.changes }
    /// DNS dashboard and log buffer (memory only), fed by the DNS proxy through the provider role.
    public nonisolated var dnsTelemetry: DNSTelemetryHub { core.dnsTelemetry }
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

    private init(settings: DaemonSettings, parts: HostParts, checkpointer: HistoryCheckpointer, environment: HostEnvironment) {
        self.settings = settings
        core = parts.core
        services = parts.services
        self.checkpointer = checkpointer
        self.environment = environment
    }

    /// The three stages, then the host: preflight validates and loads, the feature decisions are a pure value of the settings, and wiring
    /// builds the core and registers the services of the features that are on.
    public static func prepare(
        settings: DaemonSettings, keys: any ConfigurationKeyProvider, checkpointWriter: any HistoryCheckpointWriter = EncryptedHistoryCheckpointWriter(),
        environment: HostEnvironment
    ) async throws -> DaemonRuntime {
        try settings.validate()
        let features = HostFeatures(settings: settings)
        let inputs = try await HostPreflight(settings: settings, features: features, environment: environment, keys: keys).run()
        let parts = try await HostWiring(settings: settings, features: features, environment: environment, keys: keys, inputs: inputs).build()
        let checkpointer = HistoryCheckpointer(
            history: inputs.history, key: inputs.historyKey, writer: checkpointWriter, boundary: inputs.boundary,
            url: URL(fileURLWithPath: settings.historyPath), clock: environment.clock)
        return DaemonRuntime(settings: settings, parts: parts, checkpointer: checkpointer, environment: environment)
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

    /// Activates the listeners, then the history schedule and every registered service. A host starts once, and never after a stop.
    public func start(listeners override: ListenerOverride? = nil) async throws {
        guard case .prepared = phase else { throw DaemonHostError.lifecycle("Daemon already started or stopped") }
        listeners = try HostListeners.activate(
            settings: settings, override: override, core: core, subscriptions: subscriptionManager, environment: environment)
        phase = .running
        await checkpointer.start(every: TimeInterval(settings.historySaveIntervalSeconds))
        await services.startAll()
    }

    public func flushHistory() async throws {
        guard !phase.hasBegunStopping else { throw DaemonHostError.lifecycle("Daemon stopped") }
        try await checkpointer.flush()
    }

    /// Concurrent callers join one shutdown; no final archive may precede listener/I/O drains.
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
        await checkpointer.close()
        // Services first (the ticker and the schedulers) so nothing starts a new update or expiry while the listeners drain.
        await services.stopAll()
        await listeners?.stop()
        listeners = nil
        await core.coordinator.stop()
        await core.traffic.settle()
        try await checkpointer.finish()
        phase = .stopped
    }
}
