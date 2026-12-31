import Foundation
import PolicyCore

// The provider role (the filter and the DNS proxy): its protocol, flows, reports, DNS observations and DNS blocking. Original design.

/// A flow that runs already when the filter asks about it, because the service was not reachable or not free when it opened.
public enum RunningFlow: String, Codable, Sendable {
    /// The filter let it through without a decision (the fail mode).
    case undecided
    /// The service allowed it on an earlier connection of the filter, which counted its traffic until then.
    case allowed
}

/// Wire format accepted exclusively by the separately code-pinned filter-provider endpoint.
/// Receiving these bytes through the agent interface never grants provider authority.
public struct ProviderFlowEnvelope: Codable, Sendable {
    @RequestVersion public var version = WireVersion.provider
    public var id: UUID
    public var sourceAppAuditToken: Data
    public var sourceProcessAuditToken: Data?
    public var direction: Direction
    public var transport: Transport
    /// The IP protocol number of a flow that is neither TCP nor UDP, so that ICMPv6, GRE and the like are told apart. nil from an older filter.
    public var protocolNumber: UInt8?
    public var remoteAddress: String
    public var remotePort: UInt16?
    /// The port on this Mac that an incoming connection arrived at. nil for an outgoing one.
    public var localPort: UInt16?
    public var assertedHostname: String?
    public var observedAt: Date
    /// Set when the flow runs already; such a flow is decided at once and never asked about. nil for a new flow.
    public var running: RunningFlow?
    public init(
        id: UUID, sourceAppAuditToken: Data, sourceProcessAuditToken: Data? = nil, direction: Direction, transport: Transport, protocolNumber: UInt8? = nil,
        remoteAddress: String, remotePort: UInt16? = nil, localPort: UInt16? = nil, assertedHostname: String? = nil, observedAt: Date,
        running: RunningFlow? = nil
    ) {
        self.id = id
        self.sourceAppAuditToken = sourceAppAuditToken
        self.sourceProcessAuditToken = sourceProcessAuditToken
        self.direction = direction
        self.transport = transport
        self.protocolNumber = protocolNumber
        self.remoteAddress = remoteAddress
        self.remotePort = remotePort
        self.localPort = localPort
        self.assertedHostname = assertedHostname
        self.observedAt = observedAt
        self.running = running
    }
}
public struct ProviderEvaluation: Codable, Sendable {
    public enum State: String, Codable, Sendable { case pending, decided }
    public let state: State
    public let decision: ServiceDecision?
    public init(state: State, decision: ServiceDecision?) {
        self.state = state
        self.decision = decision
    }
}

public struct ProviderReport: Codable, Sendable {
    @RequestVersion public var version = WireVersion.provider
    public let flowID: UUID
    public let disposition: Action
    public let observation: TrafficObservation
    public init(flowID: UUID, disposition: Action, observation: TrafficObservation) {
        self.flowID = flowID
        self.disposition = disposition
        self.observation = observation
    }
}

/// The provider role: the filter and the DNS proxy. Every payload, both ways, is JSON built with `WireCoding`.
@objc public protocol ProviderRPC {
    func ready(withReply reply: @escaping @Sendable (Bool) -> Void)
    func report(payload: Data, withReply reply: @escaping @Sendable (Bool) -> Void)
    func evaluate(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// Filter provider role: -> `ProviderEvaluation` JSON for a flow `evaluate` answered as pending. Since 30 December 2026 the service answers
    /// once the flow is decided, so the filter leaves the call open. An older service answers `pending` at once and is asked again after a
    /// pause, and so is this one when a second call for the same flow ended the first.
    func poll(flowID: String, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    func retire(flowID: String, withReply reply: @escaping @Sendable (Bool) -> Void)
    /// DNS-proxy provider role: one completed exchange, as `DNSObservationEnvelope` JSON.
    func observeDNS(payload: Data, withReply reply: @escaping @Sendable (Bool) -> Void)
    /// DNS-proxy provider role (added 27 October 2026): -> `ActiveDNSProfileReply` JSON, so the proxy follows a profile switch
    /// without a restart. The error string is set (and the data nil) when the service cannot answer; the caller then keeps the
    /// profile it has instead of treating the failure as "no active profile".
    func activeDNSProfile(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// DNS-proxy provider role (added 30 December 2026): -> `ActiveDNSProfileReply` JSON once the state is another than the one named (its
    /// `stateID`). The proxy leaves this call open, so it hears of a change at once and asks nothing meanwhile. Only for a service whose
    /// replies carry a `stateID`. A second call on the same connection ends the first, which is then answered with the state as it is.
    func nextDNSState(stateID: String, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// DNS-proxy provider role (added 27 October 2026): `DNSMetricsReport` JSON -> `DNSTelemetryAck`. Kept in memory only.
    func sendDNSMetrics(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// DNS-proxy provider role: `DNSLogBatch` JSON -> `DNSTelemetryAck`. The ack says whether anyone is watching the log, so the proxy
    /// can stop producing entries when nobody is.
    func sendDNSLogEntries(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// DNS-proxy provider role (added 28 October 2026): -> the proxy's settings dictionary as JSON, as the app stored it with the
    /// service settings (`settings.dnsProxy`). macOS does not hand the saved `providerConfiguration` to a DNS proxy system
    /// extension, and the vendor's extension likewise takes its DNS encryption configuration from its own settings. The error
    /// string is set when none is stored.
    func dnsProxySettings(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// DNS-proxy provider role (added 28 October 2026, clone only): `DNSBlockRequest` JSON -> `DNSBlockReply` JSON, one answer per query.
    /// The proxy answers a blocked name itself instead of resolving it. The proxy fails open (resolves normally) when this errors or is slow.
    func dnsBlockDecisions(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// Filter provider role (added 29 October 2026, clone only): `FilterAvailabilityReport` JSON -> `FilterAvailabilityReply` JSON. The
    /// filter reports the flows that ended without a policy decision since its last acknowledged report and learns the fail mode
    /// (`settings.general.filterFailMode`). It asks once its bridge is running and again at most every few seconds while flows arrive;
    /// on an error it keeps the mode it has (`allow` until it learned one).
    func filterAvailability(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// Filter provider role (added 29 December 2026): -> `FlowsToEndReply` JSON, the allowed connections the filter must end now because
    /// Block All was switched on or a new rule or blocklist denies them. The service answers only once there are any, so the filter
    /// leaves one call open and asks again after each answer. A filter that asks twice gets an empty answer to the first call.
    func flowsToEnd(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
}

/// What the filter tells the service about flows that ended without a policy decision (DIP-PLAT-03), counted since the last report the
/// service acknowledged. A provider that loses the reply sends the same flows again, so the totals are a lower bound plus at most one
/// report.
public struct FilterAvailabilityReport: Codable, Equatable, Sendable {
    @RequestVersion public var version = WireVersion.provider
    /// True while the filter's saved state is damaged and the owner has not answered the launch question, so the app asks it (F-02). nil
    /// when it is not pending (or the filter predates this field).
    public var savedStatePending: Bool?
    /// Flows that ended without a policy decision, whatever the fail mode did with them.
    public var withoutDecision: UInt64
    /// Of those, the flows that met a full table (256 flows already waiting, or 10,000 tracked): overload, counted on its own.
    public var overloaded: UInt64
    /// Of those, the flows the fail mode denied.
    public var denied: UInt64
    public init(withoutDecision: UInt64 = 0, overloaded: UInt64 = 0, denied: UInt64 = 0) {
        self.withoutDecision = withoutDecision
        self.overloaded = overloaded
        self.denied = denied
    }
}

/// How the service enforces the policy, so that the filter can keep it while the service is away (F-02). `open` is Silent Allow, `ask` is
/// the interactive mode, `closed` is Block Everything or Silent Deny. The filter saves the last one it was told.
public enum FilterProtection: String, Codable, Equatable, Sendable, CaseIterable {
    case open, ask, closed
}

/// The service's answer to `filterAvailability`: the fail mode in force, and the protection the filter keeps when the service is away.
/// A nil `protection` (an answer from a service that does not send one) leaves the protection the filter already saved. The same goes for
/// a nil `damagedStateDefault`, which is what the filter uses when its saved copy is damaged.
public struct FilterAvailabilityReply: Codable, Equatable, Sendable {
    public var failMode: FilterFailMode
    public var protection: FilterProtection?
    public var damagedStateDefault: FilterDamagedDefault?
    public init(failMode: FilterFailMode, protection: FilterProtection? = nil, damagedStateDefault: FilterDamagedDefault? = nil) {
        self.failMode = failMode
        self.protection = protection
        self.damagedStateDefault = damagedStateDefault
    }
    /// A protection only a later version knows is none at all here, so that the rest of its answer still counts.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        failMode = try values.decode(FilterFailMode.self, forKey: .failMode)
        protection = try values.decodeIfPresent(String.self, forKey: .protection).flatMap(FilterProtection.init(rawValue:))
        // An answer this version does not know is no answer (nil), as in `ServiceSettings`.
        damagedStateDefault = try values.decodeIfPresent(String.self, forKey: .damagedStateDefault)
            .map(FilterDamagedDefault.init(rawValue:)).flatMap { $0.isKnown ? $0 : nil }
    }
}

/// Running connections the filter must end, at most 1,000 per answer.
public struct FlowsToEndReply: Codable, Equatable, Sendable {
    public var flowIDs: [UUID]
    public init(flowIDs: [UUID]) { self.flowIDs = flowIDs }
}

/// The only profile fact a provider learns: which profile is active. Rules, mode and profile contents stay behind the agent role. The proxy
/// follows it all the time, so the answer also tells it when to fetch its own settings again and when to report at once.
public struct ActiveDNSProfileReply: Codable, Equatable, Sendable {
    /// nil when no profile is active.
    public var profileID: String?
    public var changedAt: Date?
    /// Another number than last time: the service's settings changed, and `dnsProxySettings` may answer differently. nil from an older service.
    public var settingsRevision: UInt64?
    /// Names everything the proxy follows: the profile, the settings, the rules that block names, and whether somebody began to look at the
    /// statistics. Another one than last time is the moment to send them. Only to be handed back in `nextDNSState`. nil from a service that
    /// has to be asked again and again.
    public var stateID: String?
    public init(profileID: String?, changedAt: Date? = nil, settingsRevision: UInt64? = nil, stateID: String? = nil) {
        self.profileID = profileID
        self.changedAt = changedAt
        self.settingsRevision = settingsRevision
        self.stateID = stateID
    }
}

/// One completed DNS exchange reported by the DNS-proxy provider. Original wire design.
///
/// Only the code-pinned provider-role endpoint accepts this. The audit token is an OS fact captured
/// from the proxied DNS flow; the service resolves it to a process instance and user itself and never
/// accepts a path, UID or session claim. The service stamps its own clock, so a provider cannot extend an attribution; one that is told
/// again to a service that started anew says how old it is (`secondsAgo`), which can only shorten it.
public struct DNSObservationEnvelope: Codable, Sendable {
    @RequestVersion public var version = WireVersion.provider
    public static let maximumMessageBytes = 65_535
    public var appAuditToken: Data
    /// The DNS message exactly as the client sent it (no TCP length prefix).
    public var query: Data
    /// The DNS message exactly as it was delivered to the client.
    public var response: Data
    /// Configured resolver host (informational; names are not resolved here).
    public var resolverHost: String
    /// Numeric resolver address when the configured host was numeric. Hostname-configured resolvers
    /// (typical for DoT/DoH/DoQ) have no address available at this boundary and send nil.
    public var resolverAddress: String?
    public var resolverPort: UInt16
    /// udp, tcp, tls, https or quic (the `DNSObservedTransport` the service maps it to).
    public var resolverTransport: DNSResolverTransport
    /// How long ago the client had the answer, when the service is told again after a restart; nil for one that just happened.
    public var secondsAgo: TimeInterval?
    /// The oldest answer worth telling: as long as the service itself keeps one.
    public static let maximumAge: TimeInterval = 86_400
    public init(
        appAuditToken: Data, query: Data, response: Data, resolverHost: String, resolverAddress: String? = nil, resolverPort: UInt16,
        resolverTransport: DNSResolverTransport
    ) {
        self.appAuditToken = appAuditToken
        self.query = query
        self.response = response
        self.resolverHost = resolverHost
        self.resolverAddress = resolverAddress
        self.resolverPort = resolverPort
        self.resolverTransport = resolverTransport
    }
}

// DNS blocking (clone only): the proxy asks before it forwards a query upstream and answers a blocked name itself.
// Wire: `ProviderRPC.dnsBlockDecisions`.

/// One name the proxy is about to resolve, with the audit token of the application that asked.
public struct DNSBlockQuery: Codable, Equatable, Sendable {
    public var name: String
    /// DNS type code (1 = A, 28 = AAAA, 65 = HTTPS, ...). Not used for the decision today; carried so it can be.
    public var queryType: UInt16
    /// Audit token of the asking application. The service resolves it to path, signature and user; the proxy sends no path or UID.
    public var appAuditToken: Data
    /// The names the answer for `name` points to (CNAME), at most `maximumAliases`. With them the question is whether one of them is
    /// blocked; `name` itself was decided before it was looked up.
    public var aliases: [String]?
    public static let maximumAliases = 16
    public init(name: String, queryType: UInt16, appAuditToken: Data, aliases: [String]? = nil) {
        self.name = name
        self.queryType = queryType
        self.appAuditToken = appAuditToken
        self.aliases = aliases
    }
}
public struct DNSBlockRequest: Codable, Equatable, Sendable {
    @RequestVersion public var version = WireVersion.provider
    public static let maximumQueries = 64
    public var queries: [DNSBlockQuery]
    public init(queries: [DNSBlockQuery]) { self.queries = queries }
}
/// The decision for the query at the same index of the request.
public struct DNSBlockAnswer: Codable, Equatable, Sendable {
    public var blocked: Bool
    public var ruleID: String?
    public var groupID: String?
    /// Which of the query's `aliases` is blocked; nil when the query had none, and from an older service.
    public var alias: String?
    public init(blocked: Bool, ruleID: String? = nil, groupID: String? = nil, alias: String? = nil) {
        self.blocked = blocked
        self.ruleID = ruleID
        self.groupID = groupID
        self.alias = alias
    }
    public static let allowed = DNSBlockAnswer(blocked: false)
}
public struct DNSBlockReply: Codable, Equatable, Sendable {
    public var answers: [DNSBlockAnswer]
    /// False when the `dnsBlocking` setting is off (every answer is then "not blocked").
    public var blockingEnabled: Bool
    public init(answers: [DNSBlockAnswer], blockingEnabled: Bool = true) {
        self.answers = answers
        self.blockingEnabled = blockingEnabled
    }
}
