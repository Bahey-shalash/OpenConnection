import Clocks
import Foundation
import PolicyCore
import ProcessIdentityBoundary
import PolicyWire
import Synchronization

// DNS blocking (Pi-hole style, clone only): the DNS proxy asks the service before it forwards a query upstream, and answers a blocked name
// itself. The decision is `PolicyCoordinator.dnsBlockDecision` (a `DNSBlockMatcher` rebuilt with every policy change); this file is the
// provider-role wire format and the trusted identity lookup. Wire: `ProviderRPC.dnsBlockDecisions`, JSON via `ConfigurationWire`.

/// What the service knows about the application behind a DNS query, from its audit token.
public struct DNSQueryIdentity: Sendable {
    public var process: ProcessIdentity
    public var userID: UInt32
    public var loginSessionID: String?
    public init(process: ProcessIdentity, userID: UInt32, loginSessionID: String?) {
        self.process = process
        self.userID = userID
        self.loginSessionID = loginSessionID
    }
}
public protocol DNSQueryIdentityResolving: Sendable {
    func identity(forAuditToken token: Data) -> DNSQueryIdentity?
}

/// Production resolver: the same trusted flow resolution as filter flows (`TrustedFlowResolver`, so a helper process is attributed to
/// its responsible application exactly like its connections are), cached briefly because one process asks many questions.
public final class TrustedDNSQueryIdentityResolver: DNSQueryIdentityResolving, Sendable {
    private let cache = Mutex<[Data: (identity: DNSQueryIdentity?, at: Date)]>([:])
    private let lifetime: TimeInterval, limit: Int
    private let resolver: TrustedFlowResolver
    private let clock: any WallClock
    public init(resolver: TrustedFlowResolver, lifetime: TimeInterval = 30, limit: Int = 512, clock: any WallClock) {
        self.resolver = resolver
        self.lifetime = lifetime
        self.limit = limit
        self.clock = clock
    }
    public func identity(forAuditToken token: Data) -> DNSQueryIdentity? {
        guard token.count == AuditProcessIdentity.auditTokenByteCount else { return nil }
        let now = clock.now()
        if let hit = cache.withLock({ $0[token] }), (0..<lifetime).contains(now.timeIntervalSince(hit.at)) { return hit.identity }
        // Only the process facts are used; the destination is a placeholder the resolver needs to build a flow.
        let resolved = try? resolver.resolve(
            AuditFlowInput(id: "dns-query", sourceAppAuditToken: token, direction: .outgoing, transport: .udp, remoteAddress: "127.0.0.1", timestamp: now))
        let identity = resolved.map { DNSQueryIdentity(process: $0.flow.process, userID: $0.flow.userID, loginSessionID: $0.flow.loginSessionID) }
        cache.withLock { cache in
            if cache.count >= limit { cache.removeAll() }
            cache[token] = (identity, now)
        }
        return identity
    }
}
