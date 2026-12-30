import Clocks
import Foundation
import DNSResolver

// The DNS proxy's logic with no NetworkExtension dependency (DIP-PLAT-01): settings, routing, the query pipeline, flows, blocking
// and telemetry. The extension's providers and the host app link this module; the tests drive it with injected upstreams, sinks and
// flow I/O, without a network or an activated extension.

/// Everything the proxy asks the policy service, over its one channel: attribution, the active profile, the dashboard and log
/// push, and the blocking decisions.
public protocol DNSServiceChannel: DNSObservationSink, DNSActiveProfileSource, DNSTelemetrySink, DNSBlockChecking {}

/// The running proxy: the engine that owns the flows, the router whose system resolvers follow the network, and the two loops that
/// run beside them while a service channel exists.
public struct DNSProxyGraph: Sendable {
    public let engine: DNSProxyEngine
    public let router: DNSRoutedUpstream
    /// Follows the active profile; nil without a channel (the profile stays the one in the settings).
    public let watcher: DNSActiveProfileWatcher?
    /// Pushes the dashboard and log; nil without a channel.
    public let reporter: DNSTelemetryReporter?
    /// What every upstream sends its queries with. It learns of network changes, because it keeps connections open.
    public let transport: NetworkDNSTransport
}

/// Builds the proxy for one start from its settings, the service channel and the system resolvers (SRP-PLAT-04). Nothing runs
/// until the provider starts the watcher and the reporter.
public enum DNSProxyComposition {
    /// - `channel` is nil when the service cannot be reached through the signed bundle metadata: no attribution, telemetry,
    ///   blocking or profile switch then. Attribution also needs `settings.recordAttribution`.
    /// - `settingsChanged` runs when the service's settings or the active profile changed, and returns whether the proxy's own were read again.
    /// - Every upstream of this start shares one transport, so DoH connections are reused across routes.
    public static func make(
        settings: DNSProxySettings, channel: (any DNSServiceChannel)?, systemResolvers: DNSRoutedUpstream.SystemResolvers?, clock: any WallClock,
        settingsChanged: @escaping @Sendable () async -> Bool = { true }
    ) -> DNSProxyGraph {
        let sink = settings.recordAttribution ? channel : nil
        let delay = settings.secondaryDelay
        let timeout = settings.queryTimeout
        let transport = NetworkDNSTransport(clock: clock)
        let router = DNSRoutedUpstream(table: settings.routingTable, activeProfile: settings.activeProfile, systemResolvers: systemResolvers) {
            primary, secondary in
            try ResolverUpstream(primary: primary, secondary: secondary, secondaryDelay: delay, timeout: timeout, clock: clock, transport: transport)
        }
        // Dashboard and log: statistics are kept in memory for two minutes and reported to the service; log records only while someone watches.
        let collector = DNSTelemetryCollector(clock: clock)
        if case .encrypted(let primary, let secondary) = settings.routingTable.base { collector.setConfigured(primary: primary, secondary: secondary) }
        // Blocked names are answered here (Pi-hole style); the service decides, and a service that cannot answer in time means "resolve normally".
        let blocker = channel.map { DNSBlockGate(checker: $0, clock: clock) }
        let reporter = channel.map {
            DNSTelemetryReporter(collector: collector, sink: $0, blocker: blocker, settingsFingerprint: settings.fingerprint, clock: clock)
        }
        let handler = DNSQueryHandler(
            upstream: router, sink: sink, maximumUDPPayload: settings.maximumUDPPayload, telemetry: reporter == nil ? nil : collector, blocker: blocker,
            clock: clock)
        let limits = DNSProxyLimits(
            maximumFlows: 2 * settings.maximumConcurrentFlows, maximumFlowsPerProgram: settings.maximumConcurrentFlows,
            maximumQueriesInFlightPerFlow: settings.maximumQueriesInFlightPerFlow, idleTimeout: settings.flowIdleTimeout)
        // The channel is also the active-profile source, so a profile switch and changed settings reach the running proxy without a restart.
        let watcher = channel.map {
            DNSActiveProfileWatcher(source: $0, router: router, clock: clock, settingsChanged: settingsChanged, onAnswer: { reporter?.reportNow() })
        }
        return DNSProxyGraph(
            engine: DNSProxyEngine(handler: handler, limits: limits, clock: clock), router: router, watcher: watcher, reporter: reporter, transport: transport)
    }
}
