import Foundation
import PolicyCore
import ProcessIdentityBoundary

/// One completed DNS exchange reported by the DNS-proxy provider. Original wire design.
///
/// Only the code-pinned provider-role endpoint accepts this. The audit token is an OS fact captured
/// from the proxied DNS flow; the service resolves it to a process instance and user itself and never
/// accepts a path, UID or session claim. Times are not carried: the service stamps its own clock, so a
/// provider cannot back-date or extend an attribution.
public struct DNSObservationEnvelope: Codable, Sendable {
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
    /// `DNSObservedTransport` raw value: udp, tcp, tls, https or quic.
    public var resolverTransport: String
    public init(
        appAuditToken: Data, query: Data, response: Data, resolverHost: String, resolverAddress: String? = nil, resolverPort: UInt16, resolverTransport: String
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
/// process instance, user and network, and is not DNS validation.
public actor DNSAttributionService {
    /// Used as the cache's resolver address when the proxy only knows a resolver by name.
    public static let unspecifiedResolverAddress = "0.0.0.0"
    private let cache: DNSHostnameCache
    public let networkID: String
    public let selection: DNSNameSelection

    /// `networkID` is a single configured label until OS network discovery exists. Every observation
    /// and every lookup therefore shares one network scope; no per-network separation is claimed.
    public init(cache: DNSHostnameCache, networkID: String = "default-network", selection: DNSNameSelection = .queriedName) {
        self.cache = cache
        self.networkID = networkID
        self.selection = selection
    }
    public static func makeDefault() -> DNSAttributionService? {
        guard let cache = try? DNSHostnameCache() else { return nil }
        return DNSAttributionService(cache: cache)
    }

    @discardableResult
    public func record(_ envelope: DNSObservationEnvelope, now: Date = Date()) async throws -> DNSObservationOutcome {
        guard envelope.query.count >= 12, envelope.query.count <= DNSObservationEnvelope.maximumMessageBytes,
            envelope.response.count >= 12, envelope.response.count <= DNSObservationEnvelope.maximumMessageBytes,
            envelope.resolverHost.utf8.count <= 253, envelope.resolverPort > 0
        else { throw DNSAttributionError.invalidEnvelope }
        guard let transport = DNSObservedTransport(rawValue: envelope.resolverTransport) else { throw DNSAttributionError.unknownTransport }
        Log.debug(.dns, "DNS observation received", detail: envelope.resolverHost)
        let identity = try AuditProcessIdentity.resolveTrustedAuditToken(envelope.appAuditToken)
        let scope = try DNSObservationScope(processInstanceID: identity.subject.instanceID, userID: identity.subject.effectiveUserID, networkID: networkID)
        // A name-configured resolver keeps its server name (and bootstrap address, if any) instead of 0.0.0.0.
        let resolver =
            try
            (try? DNSResolverEndpoint(
                hostOrAddress: envelope.resolverHost, bootstrapAddress: envelope.resolverAddress, port: envelope.resolverPort, transport: transport))
            ?? DNSResolverEndpoint(address: envelope.resolverAddress ?? Self.unspecifiedResolverAddress, port: envelope.resolverPort, transport: transport)
        let token = try await cache.registerQuery(envelope.query, scope: scope, resolver: resolver, at: now)
        return try await cache.observeResponse(envelope.response, for: token, scope: scope, resolver: resolver, at: now)
    }

    /// Names for `address` observed by this exact process instance and user. nil when none.
    public func verifiedHostnames(forAddress address: String, processInstanceID: String, userID: UInt32, now: Date = Date()) async -> [String]? {
        guard let scope = try? DNSObservationScope(processInstanceID: processInstanceID, userID: userID, networkID: networkID),
            let entries = try? await cache.names(for: address, scope: scope, at: now)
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

    public func flush() async { await cache.flush() }
}
