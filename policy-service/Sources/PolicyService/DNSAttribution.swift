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
    private var confirmations = NameConfirmations()
    private var used = NamesInUse()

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
            envelope.resolverHost.utf8.count <= 253, envelope.resolverPort > 0, (0...DNSObservationEnvelope.maximumAge).contains(envelope.secondsAgo ?? 0)
        else { throw DNSAttributionError.invalidEnvelope }
        guard let transport = DNSObservedTransport(rawValue: envelope.resolverTransport.rawValue) else { throw DNSAttributionError.unknownTransport }
        Log.debug(.dns, "DNS observation received", detail: envelope.resolverHost)
        let scope = try scope(of: envelope)
        let now = clock.now().addingTimeInterval(-(envelope.secondsAgo ?? 0))
        // A name-configured resolver keeps its server name (and bootstrap address, if any) instead of 0.0.0.0.
        let resolver =
            try
            (try? DNSResolverEndpoint(
                hostOrAddress: envelope.resolverHost, bootstrapAddress: envelope.resolverAddress, port: envelope.resolverPort, transport: transport))
            ?? DNSResolverEndpoint(address: envelope.resolverAddress ?? Self.unspecifiedResolverAddress, port: envelope.resolverPort, transport: transport)
        let token = try await cache.registerQuery(envelope.query, scope: scope, resolver: resolver, at: now)
        let isRetold = envelope.secondsAgo != nil
        let outcome: DNSObservationOutcome
        do {
            outcome = try await cache.observeResponse(envelope.response, for: token, scope: scope, resolver: resolver, at: now, isRetold: isRetold)
        } catch {
            await cache.abandon(token)
            throw error
        }
        switch outcome {
        case .positive(let chain, let addresses): confirmations.record(chain: chain, addresses: addresses, at: now, isRetold: isRetold)
        case .alias(let chain): confirmations.record(chain: chain, addresses: [], at: now, isRetold: isRetold)
        case .negative, .uncacheable: break
        }
        return outcome
    }

    /// The program that asked. One that ended since can only be missing for an answer that is told again: it still says where the name leads.
    private func scope(of envelope: DNSObservationEnvelope) throws -> DNSObservationScope {
        do {
            let subject = try identity.resolve(auditToken: envelope.appAuditToken).subject
            return try DNSObservationScope(processInstanceID: subject.instanceID, userID: subject.effectiveUserID, networkID: networkID)
        } catch let error as IdentityResolutionError {
            guard envelope.secondsAgo != nil else { throw error }
            return try DNSObservationScope(processInstanceID: "ended", userID: 0, networkID: networkID)
        }
    }

    /// The verified names of a connection to `address`. The name macOS reports for it (`assertedName`) is the answer when a lookup by any
    /// program led that name to this address: it says which of several names on a shared address was meant. Otherwise the names this exact
    /// process instance and user looked up, or its helper: when the responsible app stands in front of a tool (`curl` in a terminal), the
    /// tool's lookups are recorded under the tool. Otherwise the name macOS reported before for this same pair, when it is the only one
    /// known at `address`: macOS names a connection only for about 45 seconds after the lookup, and programs reconnect later. With a second
    /// site there it could mean either, and an allow rule for the one must not open the other. nil when none.
    public func verifiedHostnames(
        forAddress address: String, processInstanceID: String?, helperInstanceID: String? = nil, userID: UInt32, assertedName: String? = nil
    ) async -> [String]? {
        let user = NamesInUse.User(process: processInstanceID, helper: helperInstanceID)
        if let name = assertedName.flatMap({ HostnameNormalizer.aceName($0, trailingDot: .stripOne) }),
            confirmations.confirms(name, at: address, now: clock.now())
        {
            used.record(name, by: user, at: clock.now())
            return [name]
        }
        for instance in [processInstanceID, helperInstanceID].compactMap(\.self) {
            if let names = await lookedUpNames(forAddress: address, by: instance, userID: userID) { return names }
        }
        // A name macOS reports now and nobody can confirm is not replaced by an older one.
        guard assertedName == nil else { return nil }
        let now = clock.now()
        let known = confirmations.names(at: address, now: now)
        return known.count == 1 && used.names(by: user, now: now).contains(known[0]) ? known : nil
    }

    private func lookedUpNames(forAddress address: String, by instance: String, userID: UInt32) async -> [String]? {
        guard let scope = try? DNSObservationScope(processInstanceID: instance, userID: userID, networkID: networkID),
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

    /// The names lookups by any program led to `address`, latest first. For a connection that carries no name and whose program looked none
    /// up itself: every UDP socket that is not connected to one server while macOS answers from its shared cache, and a TCP connection made
    /// longer after the lookup than macOS remembers it. For TCP, the names this program used before go ahead of what others looked up. The
    /// address can belong to other sites too, so such a name may only deny (`Flow.suspectedHostnames`).
    func suspectedHostnames(
        forAddress address: String, processInstanceID: String?, helperInstanceID: String?, transport: Transport
    ) -> [String] {
        let now = clock.now()
        let known = confirmations.names(at: address, now: now)
        guard transport == .tcp else { return known }
        let own = used.names(by: NamesInUse.User(process: processInstanceID, helper: helperInstanceID), now: now)
            .filter { confirmations.confirms($0, at: address, now: now) }
        return own.isEmpty ? known : own.sorted()
    }

    public func flush() async {
        confirmations = NameConfirmations()
        used = NamesInUse()
        await cache.flush()
    }
}
