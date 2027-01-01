import Clocks
import CryptoKit
import Foundation
import GroupMembershipPort
import PolicyCore
import PolicyService
import PolicyWire
import ProcessIdentityBoundary
import TrafficStats

/// What wiring built: the core every host has and the ordered services the settings turned on.
struct HostParts: Sendable {
    let core: HostCore
    let services: HostServices
}

/// The second stage of `DaemonRuntime.prepare`: builds the core collaborators from what preflight loaded, passing the ports explicitly,
/// imports the retired history archive into the statistics store (`LegacyHistoryImport`), then registers the expiry ticker and each enabled
/// feature's services. It decides nothing about which features run.
struct HostWiring {
    let settings: DaemonSettings
    let features: HostFeatures
    let environment: HostEnvironment
    let keys: any ConfigurationKeyProvider
    let inputs: HostInputs

    func build() async throws -> HostParts {
        let core = try await makeCore()
        let liveness = LifecycleBackedLiveness(
            tracker: core.lifecycle, fallback: environment.liveness ?? AuditTokenLiveness(codeSigning: environment.codeSigning))
        // Before any listener opens: a rule of an earlier login must not answer the first connection after a restart.
        await core.configuration.removeEndedRules(bootID: BootIdentity.current(), liveness: liveness)
        // The retired history's archive goes into the statistics store once the store is open; whatever happens, the host runs on.
        _ = await LegacyHistoryImport(url: URL(fileURLWithPath: settings.historyPath), key: inputs.historyKey, fileSystem: environment.fileSystem)
            .run(into: core.traffic)
        var services = HostServices()
        services.register(makeTicker(core, liveness: liveness))
        services.register(PauseEnd(configuration: core.configuration, changes: core.changes, clock: environment.clock))
        services.register(EndedRulesCleanup(configuration: core.configuration, liveness: liveness, clock: environment.clock))
        services.register(
            LoginSessionFollower(
                source: environment.loginSessions ?? SystemLoginSessions(), configuration: core.configuration, clock: environment.clock))
        let context = HostBuildContext(settings: settings, features: features, environment: environment, core: core)
        for feature in HostFeatureCatalog.enabled(features) { try await feature.register(into: &services, context: context) }
        return HostParts(core: core, services: services)
    }

    private func makeCore() async throws -> HostCore {
        let clock = environment.clock
        // Who a process is: one resolver on the code-signing port and the clock, shared by the flow, DNS and identity-guard paths.
        // It remembers a program while the kernel says the program did not change, so a new connection does not check the signature again.
        let identity = RememberingIdentityResolver(
            checking: ProcessIdentityResolver(inspector: environment.codeSigning, clock: clock), kernel: environment.codeSigning, clock: clock)
        let flowResolver = TrustedFlowResolver(identity: identity, responsible: .kernel(resolver: identity))
        let alarm = WakeableSleep(clock: clock)
        // A statistics store that is rolled back or damaged does not stop the host: the hub reports it (HostStatus.statistics).
        let traffic = try TrafficStatsHub(
            directory: URL(fileURLWithPath: settings.resolvedTrafficStatsPath), key: inputs.trafficKey, clock: clock,
            fileSystem: environment.fileSystem,
            generationProtection: GenerationProtectionFactory.make(
                settings: settings, key: inputs.trafficKey, override: environment.generationCounter, fileSystem: environment.fileSystem),
            onWork: { alarm.wake() })
        let changes = ServiceChangeHub()
        // A new question needs its deadline watched, and its process.
        changes.observe { if $0.contains(.prompts) { alarm.wake() } }
        let lifecycle = ProcessLifecycleTracker(clock: clock)
        let coordinator = try makeCoordinator(traffic: traffic, changes: changes, lifecycle: lifecycle, identity: identity)
        let configuration = try await makeConfiguration(coordinator: coordinator, traffic: traffic, changes: changes)
        // DNS dashboard and log: memory only; other users' entries follow the same setting as the connection list.
        let dnsTelemetry = DNSTelemetryHub(clock: clock)
        dnsTelemetry.follow(changes)
        dnsTelemetry.setOthersHiddenProvider { await configuration.enforcedSettings().hideConnectionsFromOtherUsers }
        return HostCore(
            coordinator: coordinator, configuration: configuration,
            accessLog: ProgramAccessLog(
                url: URL(fileURLWithPath: settings.resolvedAccessLogPath), clock: clock, fileSystem: environment.fileSystem, onWork: { alarm.wake() }),
            traffic: traffic, changes: changes, dnsTelemetry: dnsTelemetry,
            lifecycle: lifecycle, identity: identity, flowResolver: flowResolver, removal: DataRemovalOrder(clock: clock), alarm: alarm)
    }

    private func makeCoordinator(
        traffic: TrafficStatsHub, changes: ServiceChangeHub, lifecycle: ProcessLifecycleTracker, identity: any ProcessIdentityResolving
    ) throws -> PolicyCoordinator {
        let clock = environment.clock
        let codeSigning = environment.codeSigning
        let signatureLiveness = AuditTokenLiveness(codeSigning: codeSigning)
        // Exit events from the Endpoint Security extension settle "ended" without a SecCode lookup; everything else falls back to it.
        let liveness = LifecycleBackedLiveness(tracker: lifecycle, fallback: environment.liveness ?? signatureLiveness)
        let identityGuard = inputs.requirements.map { ApplicationIdentityGuard(store: $0, codeSigning: codeSigning, clock: clock) }
        return try PolicyCoordinator(
            policy: inputs.policy, clock: clock, observer: traffic, liveness: liveness, changes: changes, identityGuard: identityGuard,
            appleVerifier: AuditTokenAppleVerifier(checker: CodeSignatureChecker(inspector: codeSigning, clock: clock), clock: clock),
            ancestry: KernelProcessAncestry(liveness: signatureLiveness),
            blockAllExemptions: .openConnection(
                agentTeam: settings.agentTeam, agentBundleIdentifiers: settings.agentBundleIdentifiers, providerTeam: settings.providerTeam,
                providerBundleIdentifier: settings.providerBundleIdentifier))
    }

    private func makeConfiguration(coordinator: PolicyCoordinator, traffic: TrafficStatsHub, changes: ServiceChangeHub) async throws -> ConfigurationService {
        let keyIdentifier = settings.resolvedConfigurationKeyIdentifier
        let configuration = try await ConfigurationService(
            store: inputs.configurationStore,
            settingsStore: settings.settingsStore(keys: keys),
            keyIdentifier: keyIdentifier, loaded: inputs.stored, activeProfileID: settings.activeProfileID, coordinator: coordinator, traffic: traffic,
            stateStore: settings.stateStore(keys: keys), changes: changes,
            filterVerifier: FilterVerifier(changes: changes, systemNamesOutdated: environment.forgetSystemNames),
            carefulStart: environment.starts?.repairs ?? .none)
        if let persist = environment.persistConfigurationKey { await configuration.setKeyRotationHandler(persist) }
        let writers = settings.configurationWriters(membership: environment.groupMembership)
        changes.setStateProvider { principal in
            let summary = await configuration.summary(for: principal.userID)
            return ChangeState(
                revisions: summary.revisions, activeProfileID: summary.activeProfileID,
                pendingPromptCount: await coordinator.pendingPromptCount(for: principal, administrator: writers.includes(principal.userID)),
                filterMismatchCount: configuration.filterVerifier.mismatchCount)
        }
        return configuration
    }

    /// Prompt deadlines expire on the service clock even when no RPC arrives; batched monitor hides, new program builds and the record of
    /// program access are written too.
    /// The same tick looks for prompts whose process has ended, which announces a prompt change to subscribed agents, and closes the
    /// connections an ended process left open in the history.
    private func makeTicker(_ core: HostCore, liveness: any ProcessLivenessChecking) -> ServiceTicker {
        let traffic = core.traffic
        let coordinator = core.coordinator
        let accessLog = core.accessLog
        return ServiceTicker.expiry(
            of: coordinator, interval: settings.resolvedExpiryInterval, clock: environment.clock, alarm: core.alarm,
            also: { now in
                await coordinator.forgetEnded(await traffic.closeEndedConnections(liveness: liveness))
                await traffic.settle()
                await traffic.saveBuilds(at: now)
                accessLog.saveDue()
                await coordinator.refreshProcessLiveness()
                return [await traffic.secondsUntilDue(), accessLog.secondsUntilDue].compactMap { $0 }.min()
            })
    }
}

extension DaemonSettings {
    /// Who may write the configuration, and so answers for the programs macOS runs under its own accounts.
    func configurationWriters(membership: any GroupMembership) -> ConfigurationWriters {
        ConfigurationWriters(listed: configurationWriterUserIDs, membership: membership)
    }
}
