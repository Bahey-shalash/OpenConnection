import Foundation
import PolicyCore
import ProcessIdentityBoundary

// DNS blocking (Pi-hole style, clone only): the DNS proxy asks the service before it forwards a query upstream, and answers a blocked name
// itself. The decision is `PolicyCoordinator.dnsBlockDecision` (a `DNSBlockMatcher` rebuilt with every policy change); this file is the
// provider-role wire format and the trusted identity lookup. Wire: `ProviderRPC.dnsBlockDecisions`, JSON via `ConfigurationWire`.

/// One name the proxy is about to resolve, with the audit token of the application that asked.
public struct DNSBlockQuery: Codable, Equatable, Sendable {
    public var name: String
    /// DNS type code (1 = A, 28 = AAAA, 65 = HTTPS, ...). Not used for the decision today; carried so it can be.
    public var queryType: UInt16
    /// Audit token of the asking application. The service resolves it to path, signature and user; the proxy sends no path or UID.
    public var appAuditToken: Data
    public init(name: String, queryType: UInt16, appAuditToken: Data) {
        self.name = name
        self.queryType = queryType
        self.appAuditToken = appAuditToken
    }
}
public struct DNSBlockRequest: Codable, Equatable, Sendable {
    public static let maximumQueries = 64
    public var queries: [DNSBlockQuery]
    public init(queries: [DNSBlockQuery]) { self.queries = queries }
}
/// The decision for the query at the same index of the request.
public struct DNSBlockAnswer: Codable, Equatable, Sendable {
    public var blocked: Bool
    public var ruleID: String?
    public var groupID: String?
    public init(blocked: Bool, ruleID: String? = nil, groupID: String? = nil) {
        self.blocked = blocked
        self.ruleID = ruleID
        self.groupID = groupID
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
public final class TrustedDNSQueryIdentityResolver: DNSQueryIdentityResolving, @unchecked Sendable {
    private let lock = NSLock()
    private var cache: [Data: (identity: DNSQueryIdentity?, at: Date)] = [:]
    private let lifetime: TimeInterval, limit: Int
    private let clock: @Sendable () -> Date
    public init(lifetime: TimeInterval = 30, limit: Int = 512, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.lifetime = lifetime
        self.limit = limit
        self.clock = clock
    }
    public func identity(forAuditToken token: Data) -> DNSQueryIdentity? {
        guard token.count == AuditProcessIdentity.auditTokenByteCount else { return nil }
        let now = clock()
        if let hit = lock.withLock({ cache[token] }), now.timeIntervalSince(hit.at) < lifetime { return hit.identity }
        // Only the process facts are used; the destination is a placeholder the resolver needs to build a flow.
        let resolved = try? TrustedFlowResolver.resolve(
            AuditFlowInput(id: "dns-query", sourceAppAuditToken: token, direction: .outgoing, transport: .udp, remoteAddress: "127.0.0.1", timestamp: now))
        let identity = resolved.map { DNSQueryIdentity(process: $0.flow.process, userID: $0.flow.userID, loginSessionID: $0.flow.loginSessionID) }
        lock.withLock {
            if cache.count >= limit { cache.removeAll() }
            cache[token] = (identity, now)
        }
        return identity
    }
}
