import Foundation
import PolicyService
import PolicyWire

/// The pinned XPC roles of a started host: the provider (the filter), the agent (the app and its command line tool) and, when configured, the
/// lifecycle role of the Endpoint Security extension.
struct HostListeners {
    let provider: AuthenticatedProviderListener
    let agent: AuthenticatedAgentListener
    let lifecycle: AuthenticatedLifecycleListener?

    /// Builds the roles from the settings (or from `override`, which replaces the Mach services and the pins) and activates them. `onRequest` runs
    /// for every question of the filter and the DNS proxy that someone waits for.
    static func activate(
        settings: DaemonSettings, override: ListenerOverride?, core: HostCore, subscriptions: SubscriptionManager?, environment: HostEnvironment,
        onRequest: (@Sendable () -> Void)?
    ) throws -> HostListeners {
        let providerPin = try override?.providerPin ?? .developer(team: settings.providerTeam, bundleIdentifier: settings.providerBundleIdentifier)
        let agentPin = try override?.agentPin ?? .developer(team: settings.agentTeam, bundleIdentifiers: settings.agentBundleIdentifiers)
        let lifecycle = try makeLifecycle(settings: settings, override: override, core: core)
        let provider = makeProvider(
            listener: override?.provider ?? NSXPCListener(machServiceName: settings.providerMachService), pin: providerPin, core: core,
            environment: environment, onRequest: onRequest)
        let agent = try makeAgent(
            listener: override?.agent ?? NSXPCListener(machServiceName: settings.agentMachService), pin: agentPin, settings: settings, core: core,
            subscriptions: subscriptions, environment: environment)
        provider.activate()
        agent.activate()
        Log.notice(.ipc, "Listeners active (provider, agent)\(lifecycle == nil ? "" : ", lifecycle")")
        lifecycle?.activate()
        return HostListeners(provider: provider, agent: agent, lifecycle: lifecycle)
    }

    /// Invalidates the lifecycle role, then stops the provider and the agent, which wait for the calls in flight.
    func stop() async {
        lifecycle?.invalidate()
        await provider.stop()
        await agent.stop()
    }

    private static func makeProvider(
        listener: NSXPCListener, pin: PeerCodePin, core: HostCore, environment: HostEnvironment, onRequest: (@Sendable () -> Void)?
    ) -> AuthenticatedProviderListener {
        let clock = environment.clock
        let configuration = core.configuration
        return AuthenticatedProviderListener(
            listener: listener, pin: pin, coordinator: core.coordinator, flowResolver: core.flowResolver,
            dns: DNSAttributionService.makeDefault(identity: core.identity, clock: clock), traffic: core.traffic,
            verifier: configuration.filterVerifier, dnsTelemetry: core.dnsTelemetry,
            processResolver: AuditDNSProcessResolver(identity: core.identity, clock: clock),
            proxySettings: { [configuration] in await configuration.dnsProxySettings() },
            dnsBlockingEnabled: { [configuration] in await configuration.enforcedSettings().blocksNames },
            failMode: { [configuration] in await configuration.enforcedSettings().filterFailMode },
            protection: { [configuration] in await configuration.filterProtection() },
            damagedStateDefault: { [configuration] in await configuration.enforcedSettings().filterDamagedStateDefault },
            queryIdentity: TrustedDNSQueryIdentityResolver(resolver: core.flowResolver, clock: clock), onRequest: onRequest)
    }

    private static func makeAgent(
        listener: NSXPCListener, pin: PeerCodePin, settings: DaemonSettings, core: HostCore, subscriptions: SubscriptionManager?,
        environment: HostEnvironment
    ) throws -> AuthenticatedAgentListener {
        let app = try PeerCodePin.developer(team: settings.agentTeam, bundleIdentifier: settings.agentBundleIdentifier)
        return AuthenticatedAgentListener(
            listener: listener, pin: pin, coordinator: core.coordinator, configuration: core.configuration,
            traffic: core.traffic, writers: settings.configurationWriters(membership: environment.groupMembership),
            subscriptions: subscriptions, changes: core.changes, originClassifier: environment.originClassifier ?? SignedAppOriginClassifier(app: app),
            dnsTelemetry: core.dnsTelemetry, accessLog: core.accessLog, removal: core.removal)
    }

    /// The Endpoint Security extension's own pinned role. A new batch re-checks prompts at once, so a process that just exited cancels now.
    private static func makeLifecycle(settings: DaemonSettings, override: ListenerOverride?, core: HostCore) throws -> AuthenticatedLifecycleListener? {
        guard let (service, team, bundle) = settings.lifecycle.configured else { return nil }
        let coordinator = core.coordinator
        return AuthenticatedLifecycleListener(
            listener: override?.lifecycle ?? NSXPCListener(machServiceName: service),
            pin: try override?.lifecyclePin ?? .developer(team: team, bundleIdentifier: bundle), tracker: core.lifecycle,
            onBatch: { Task { await coordinator.refreshProcessLiveness() } })
    }
}
