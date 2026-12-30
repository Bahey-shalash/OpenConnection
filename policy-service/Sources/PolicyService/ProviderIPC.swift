import Clocks
import Foundation
import PolicyCore
import ProcessIdentityBoundary
import PolicyWire

/// Per-connection object of the provider role: checks each message against the connection, bounds and decodes it, and hands it
/// to the connection's flow session (the filter's calls) or DNS handler (the DNS proxy's calls).
private final class ProviderEndpoint: NSObject, ProviderRPC, Sendable {
    let session: ProviderFlowSession
    let dns: ProviderDNSHandler
    let binding: ConnectionBinding
    let presence: ProviderPresence?
    let onRequest: (@Sendable () -> Void)?
    init(
        session: ProviderFlowSession, dns: ProviderDNSHandler, binding: ConnectionBinding, presence: ProviderPresence?, onRequest: (@Sendable () -> Void)?
    ) {
        self.session = session
        self.dns = dns
        self.binding = binding
        self.presence = presence
        self.onRequest = onRequest
    }
    func ready(withReply reply: @escaping @Sendable (Bool) -> Void) { reply(binding.holdsForCurrentMessage()) }
    func report(payload: Data, withReply reply: @escaping @Sendable (Bool) -> Void) {
        guard binding.holdsForCurrentMessage(), payload.count <= 65_536, let value = try? WireCoding.decoder.decode(ProviderReport.self, from: payload) else {
            reply(false)
            return
        }
        Task {
            do {
                try await session.report(value)
                reply(true)
            } catch { reply(false) }
        }
    }
    func evaluate(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        guard binding.holdsForCurrentMessage(), payload.count <= 65_536 else {
            reply(nil, "Invalid provider request")
            return
        }
        let envelope: ProviderFlowEnvelope
        do { envelope = try WireCoding.decoder.decode(ProviderFlowEnvelope.self, from: payload) } catch {
            reply(nil, "Malformed provider request")
            return
        }
        presence?.saw(.filter, on: session.owner)
        onRequest?()
        Task {
            do { reply(try WireCoding.encoder.encode(await session.evaluate(envelope)), nil) } catch {
                Log.info(.filter, "Provider flow rejected")
                reply(nil, "Provider flow rejected")
            }
        }
    }
    func poll(flowID: String, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        guard binding.holdsForCurrentMessage(), let id = UUID(uuidString: flowID), id.uuidString == flowID else {
            reply(nil, "Invalid flow identifier")
            return
        }
        Task {
            do { reply(try WireCoding.encoder.encode(await session.poll(flowID)), nil) } catch { reply(nil, "Flow not owned by this connection") }
        }
    }
    func retire(flowID: String, withReply reply: @escaping @Sendable (Bool) -> Void) {
        guard binding.holdsForCurrentMessage(), let id = UUID(uuidString: flowID), id.uuidString == flowID else {
            reply(false)
            return
        }
        Task { reply(await session.retire(flowID)) }
    }
    func activeDNSProfile(withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        guard binding.holdsForCurrentMessage() else {
            reply(nil, ServiceReplyError.unauthorized.wire)
            return
        }
        presence?.saw(.dnsProxy, on: session.owner)
        Task {
            do { reply(try WireCoding.encoder.encode(await dns.activeDNSProfile()), nil) } catch { reply(nil, ServiceReplyError.wire(for: error)) }
        }
    }
    func nextDNSState(stateID: String, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        guard binding.holdsForCurrentMessage() else {
            reply(nil, ServiceReplyError.unauthorized.wire)
            return
        }
        guard stateID.utf8.count <= 4_096 else {
            reply(nil, ServiceReplyError.invalid("State identifier").wire)
            return
        }
        presence?.saw(.dnsProxy, on: session.owner)
        Task {
            do { reply(try WireCoding.encoder.encode(await dns.nextDNSState(after: stateID)), nil) } catch { reply(nil, ServiceReplyError.wire(for: error)) }
        }
    }
    func dnsProxySettings(withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        guard binding.holdsForCurrentMessage() else {
            reply(nil, ServiceReplyError.unauthorized.wire)
            return
        }
        presence?.saw(.dnsProxy, on: session.owner)
        Task {
            do { reply(try await dns.dnsProxySettings(), nil) } catch { reply(nil, ServiceReplyError.wire(for: error)) }
        }
    }
    func filterAvailability(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        guard binding.holdsForCurrentMessage() else {
            reply(nil, ServiceReplyError.unauthorized.wire)
            return
        }
        guard payload.count <= 65_536, let report = try? WireCoding.decoder.decode(FilterAvailabilityReport.self, from: payload) else {
            reply(nil, ServiceReplyError.invalid("Malformed availability report").wire)
            return
        }
        presence?.saw(.filter, on: session.owner)
        onRequest?()
        Task {
            do { reply(try WireCoding.encoder.encode(await session.filterAvailability(report)), nil) } catch { reply(nil, ServiceReplyError.wire(for: error)) }
        }
    }
    func flowsToEnd(withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        guard binding.holdsForCurrentMessage() else {
            reply(nil, ServiceReplyError.unauthorized.wire)
            return
        }
        Task {
            do { reply(try WireCoding.encoder.encode(await session.flowsToEnd()), nil) } catch { reply(nil, ServiceReplyError.wire(for: error)) }
        }
    }
    func dnsBlockDecisions(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        guard binding.holdsForCurrentMessage() else {
            reply(nil, ServiceReplyError.unauthorized.wire)
            return
        }
        guard payload.count <= 65_536, let request = try? WireCoding.decoder.decode(DNSBlockRequest.self, from: payload) else {
            reply(nil, ServiceReplyError.invalid("Malformed block request").wire)
            return
        }
        presence?.saw(.dnsProxy, on: session.owner)
        onRequest?()
        Task {
            do { reply(try WireCoding.encoder.encode(await dns.dnsBlockDecisions(request)), nil) } catch {
                reply(nil, ServiceReplyError.wire(for: error))
            }
        }
    }
    func sendDNSMetrics(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        guard binding.holdsForCurrentMessage() else {
            reply(nil, ServiceReplyError.unauthorized.wire)
            return
        }
        guard payload.count <= 65_536, let report = try? WireCoding.decoder.decode(DNSMetricsReport.self, from: payload) else {
            reply(nil, ServiceReplyError.invalid("Malformed metrics").wire)
            return
        }
        presence?.saw(.dnsProxy, on: session.owner)
        presence?.runs(settings: report.settingsFingerprint, on: session.owner)
        presence?.follows(blockingRevision: report.followedBlockingRevision)
        Task {
            do { reply(try WireCoding.encoder.encode(await dns.sendDNSMetrics(report)), nil) } catch {
                reply(nil, ServiceReplyError.wire(for: error))
            }
        }
    }
    func sendDNSLogEntries(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        guard binding.holdsForCurrentMessage() else {
            reply(nil, ServiceReplyError.unauthorized.wire)
            return
        }
        guard payload.count <= 524_288, let batch = try? WireCoding.decoder.decode(DNSLogBatch.self, from: payload) else {
            reply(nil, ServiceReplyError.invalid("Malformed log entries").wire)
            return
        }
        Task {
            do { reply(try WireCoding.encoder.encode(await dns.sendDNSLogEntries(batch)), nil) } catch {
                reply(nil, ServiceReplyError.wire(for: error))
            }
        }
    }
    func observeDNS(payload: Data, withReply reply: @escaping @Sendable (Bool) -> Void) {
        guard binding.holdsForCurrentMessage(), payload.count <= 262_144,
            let envelope = try? WireCoding.decoder.decode(DNSObservationEnvelope.self, from: payload)
        else {
            reply(false)
            return
        }
        Task {
            do {
                try await dns.observeDNS(envelope)
                reply(true)
            } catch { reply(false) }
        }
    }
}

/// Separate provider role; never expose this interface to the user-agent role.
public final class AuthenticatedProviderListener: NSObject, NSXPCListenerDelegate, Sendable {
    private let reference: XPCListenerReference
    public var listener: NSXPCListener { reference.listener }
    private let coordinator: PolicyCoordinator
    private let flowResolver: TrustedFlowResolver
    private let dns: DNSAttributionService?
    private let traffic: TrafficStatsHub?
    private let bootID: String?
    private let verifier: FilterVerifier?
    private let failMode: (@Sendable () async -> FilterFailMode)?
    private let protection: (@Sendable () async -> FilterProtection)?
    private let damagedStateDefault: (@Sendable () async -> FilterDamagedDefault?)?
    private let dnsServices: ProviderDNSHandler.Services
    private let onRequest: (@Sendable () -> Void)?
    private let connections: PinnedConnections<ProviderFlowSession>
    /// - Parameter verifier: pass `ConfigurationService.filterVerifier` so the filter-verification setting takes effect.
    /// - Parameter proxySettings: the DNS proxy's stored settings (`ConfigurationService.dnsProxySettings`), served to the proxy at start.
    /// - Parameter dnsBlockingEnabled: the `dnsBlocking` setting (`{ await configuration.enforcedSettings().dnsBlocking }`); nil means on.
    /// - Parameter failMode: the `filterFailMode` setting (`{ await configuration.enforcedSettings().filterFailMode }`) the filter fetches
    ///   with `filterAvailability`; nil means `allow`.
    /// - Parameter onRequest: runs on the connection's own queue for every question that someone waits for (a flow, a name, the availability).
    /// - Parameter flowResolver, dns, processResolver, queryIdentity: who is behind a flow, a DNS observation and a DNS query. The
    ///   defaults are the live adapters on the system clock, for the client packages' tests; the daemon passes every one of them.
    public init(
        listener: NSXPCListener, pin: PeerCodePin, coordinator: PolicyCoordinator, flowResolver: TrustedFlowResolver = .live,
        dns: DNSAttributionService? = DNSAttributionService.makeDefault(identity: ProcessIdentityResolver.live, clock: SystemClock()),
        traffic: TrafficStatsHub? = nil, bootID: String? = BootIdentity.current(), verifier: FilterVerifier? = nil,
        dnsTelemetry: DNSTelemetryHub? = nil,
        processResolver: any DNSProcessResolving = AuditDNSProcessResolver(identity: ProcessIdentityResolver.live, clock: SystemClock()),
        proxySettings: (@Sendable () async -> Data?)? = nil, dnsBlockingEnabled: (@Sendable () async -> Bool)? = nil,
        failMode: (@Sendable () async -> FilterFailMode)? = nil,
        protection: (@Sendable () async -> FilterProtection)? = nil,
        damagedStateDefault: (@Sendable () async -> FilterDamagedDefault?)? = nil,
        queryIdentity: any DNSQueryIdentityResolving = TrustedDNSQueryIdentityResolver(resolver: .live, clock: SystemClock()),
        onRequest: (@Sendable () -> Void)? = nil
    ) {
        self.reference = XPCListenerReference(listener: listener)
        self.connections = PinnedConnections(role: .provider, pin: pin)
        self.coordinator = coordinator
        self.flowResolver = flowResolver
        self.dns = dns
        self.traffic = traffic
        self.bootID = bootID
        self.verifier = verifier
        self.failMode = failMode
        self.protection = protection
        self.damagedStateDefault = damagedStateDefault
        self.onRequest = onRequest
        self.dnsServices = ProviderDNSHandler.Services(
            policy: coordinator, attribution: dns, telemetry: dnsTelemetry, traffic: traffic, bootID: bootID, processResolver: processResolver,
            queryIdentity: queryIdentity, proxySettings: proxySettings, dnsBlockingEnabled: dnsBlockingEnabled)
        super.init()
        listener.delegate = self
    }
    public func activate() { connections.activate(listener) }
    /// Initiates shutdown. Use the awaited `stop()` to drain asynchronous reports and close the connections' flows.
    public func invalidate() {
        for session in connections.beginShutdown(listener) { Task { await session.close() } }
    }
    public func stop() async {
        for session in connections.beginShutdown(listener) { await session.close() }
    }
    /// One gate per connection: the flow session and the DNS handler share it, so the connection's close drains both.
    public func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let gate = ListenerOperationGate()
        let session = ProviderFlowSession(
            admission: coordinator, flowResolver: flowResolver, dns: dns, traffic: traffic, bootID: bootID, verifier: verifier,
            failMode: failMode, protection: protection, damagedStateDefault: damagedStateDefault, gate: gate,
            dnsNews: dnsServices.telemetry?.proxyNews)
        let endpoint = ProviderEndpoint(
            session: session, dns: ProviderDNSHandler(services: dnsServices, gate: gate, owner: session.owner), binding: ConnectionBinding(connection),
            presence: verifier?.presence, onRequest: onRequest)
        return connections.accept(
            connection, exported: endpoint, entry: session, invalidated: { [presence = verifier?.presence] in presence?.ended(session.owner) },
            ended: { await session.close() })
    }
}
