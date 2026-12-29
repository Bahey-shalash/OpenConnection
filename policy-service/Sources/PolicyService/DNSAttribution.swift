import Clocks
import Foundation
import PolicyCore
import ProcessIdentityBoundary
import PolicyWire

public enum DNSAttributionError: Error, Equatable { case invalidEnvelope, unknownTransport }

/// Which names of an observed CNAME chain become `Flow.verifiedHostnames`.
public enum DNSNameSelection: Sendable {
    /// Only the name the client asked for. Original design choice: the engine treats more than one
    /// verified name as an unresolved aggregation for host/domain rules, and every CDN-fronted
    /// name would otherwise carry a second, intermediate name.
    case queriedName
    /// Every name in the chain (question and CNAME targets).
    case fullChain
}

/// Service-side owner of the clone's DNS attribution cache. Observations arrive only from the
/// provider-role IPC; lookups happen when a later socket flow is admitted. Attribution is scoped to
/// process instance, user and network, except that a lookup by any program confirms the name macOS reports for a connection. It is not
/// DNS validation.
public actor DNSAttributionService {
    /// Used as the cache's resolver address when the proxy only knows a resolver by name.
    public static let unspecifiedResolverAddress = "0.0.0.0"
    private let cache: DNSHostnameCache
    private let identity: any ProcessIdentityResolving
    private let clock: any WallClock
    public let networkID: String
    public let selection: DNSNameSelection
    private struct Confirmation: Hashable { let name: String, address: String }
    /// Which name had which address in an answer to any program, and when it was last seen. macOS answers most lookups from a cache all
    /// programs share, so the program that connects is rarely the one whose lookup was observed.
    private var confirmations: [Confirmation: Date] = [:]
    /// How long a confirmation counts. Longer than most TTLs, because programs keep using an address they have looked up.
    static let confirmationLifetime: TimeInterval = 3_600
    static let maximumConfirmations = 16_384

    /// `networkID` is a single configured label until OS network discovery exists. Every observation
    /// and every lookup therefore shares one network scope; no per-network separation is claimed.
    /// `identity` resolves the observing process and `clock` dates observations and lookups (the service's time, so the
    /// attribution lifetime follows the same clock as the rest of the service). The defaults are the live adapters, for the
    /// client packages' tests; the daemon passes its own.
    public init(
        cache: DNSHostnameCache, networkID: String = "default-network", selection: DNSNameSelection = .queriedName,
        identity: any ProcessIdentityResolving = ProcessIdentityResolver.live, clock: any WallClock = SystemClock()
    ) {
        self.cache = cache
        self.networkID = networkID
        self.selection = selection
        self.identity = identity
        self.clock = clock
    }
    public static func makeDefault(identity: any ProcessIdentityResolving, clock: any WallClock) -> DNSAttributionService? {
        guard let cache = try? DNSHostnameCache() else { return nil }
        return DNSAttributionService(cache: cache, identity: identity, clock: clock)
    }

    @discardableResult
    public func record(_ envelope: DNSObservationEnvelope) async throws -> DNSObservationOutcome {
        guard envelope.query.count >= 12, envelope.query.count <= DNSObservationEnvelope.maximumMessageBytes,
            envelope.response.count >= 12, envelope.response.count <= DNSObservationEnvelope.maximumMessageBytes,
            envelope.resolverHost.utf8.count <= 253, envelope.resolverPort > 0
        else { throw DNSAttributionError.invalidEnvelope }
        guard let transport = DNSObservedTransport(rawValue: envelope.resolverTransport.rawValue) else { throw DNSAttributionError.unknownTransport }
        Log.debug(.dns, "DNS observation received", detail: envelope.resolverHost)
        let identity = try identity.resolve(auditToken: envelope.appAuditToken)
        let now = clock.now()
        let scope = try DNSObservationScope(processInstanceID: identity.subject.instanceID, userID: identity.subject.effectiveUserID, networkID: networkID)
        // A name-configured resolver keeps its server name (and bootstrap address, if any) instead of 0.0.0.0.
        let resolver =
            try
            (try? DNSResolverEndpoint(
                hostOrAddress: envelope.resolverHost, bootstrapAddress: envelope.resolverAddress, port: envelope.resolverPort, transport: transport))
            ?? DNSResolverEndpoint(address: envelope.resolverAddress ?? Self.unspecifiedResolverAddress, port: envelope.resolverPort, transport: transport)
        let token = try await cache.registerQuery(envelope.query, scope: scope, resolver: resolver, at: now)
        let outcome = try await cache.observeResponse(envelope.response, for: token, scope: scope, resolver: resolver, at: now)
        if case .positive(let name, let addresses) = outcome { confirm(name, addresses, at: now) }
        return outcome
    }
    private func confirm(_ name: String, _ addresses: Set<String>, at now: Date) {
        for address in addresses { confirmations[Confirmation(name: name, address: address)] = now }
        guard confirmations.count > Self.maximumConfirmations else { return }
        // Make room for a quarter at once, the oldest first, so a full table is not sorted for every answer.
        let oldest = confirmations.sorted { $0.value < $1.value }.prefix(confirmations.count - Self.maximumConfirmations * 3 / 4)
        for (key, _) in oldest { confirmations.removeValue(forKey: key) }
    }

    /// The verified names of a connection to `address`. The name macOS reports for it (`assertedName`) is the answer when a lookup by any
    /// program gave that name this address: it says which of several names on a shared address was meant. Otherwise the names this exact
    /// process instance and user looked up. nil when none.
    public func verifiedHostnames(forAddress address: String, processInstanceID: String?, userID: UInt32, assertedName: String? = nil) async -> [String]? {
        if let name = assertedName.flatMap({ HostnameNormalizer.aceName($0, trailingDot: .stripOne) }),
            let seen = confirmations[Confirmation(name: name, address: address)], clock.now().timeIntervalSince(seen) < Self.confirmationLifetime
        {
            return [name]
        }
        guard let processInstanceID, let scope = try? DNSObservationScope(processInstanceID: processInstanceID, userID: userID, networkID: networkID),
            let entries = try? await cache.names(for: address, scope: scope, at: clock.now())
        else { return nil }
        var names: [String] = []
        for entry in entries {
            let candidates: [String]
            switch selection {
            case .queriedName: candidates = entry.cnameChain.first.map { [$0] } ?? []
            case .fullChain: candidates = entry.cnameChain
            }
            for name in candidates where entry.hostname == name && !names.contains(name) { names.append(name) }
        }
        return names.isEmpty ? nil : names.sorted()
    }

    public func flush() async {
        confirmations.removeAll()
        await cache.flush()
    }
}
