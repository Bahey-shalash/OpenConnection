import Clocks
import Foundation
import DNSResolver

/// Where the upstream answer came from.
struct DNSUpstreamAnswer: Sendable {
    let response: Data
    let endpoint: ResolverEndpoint
    /// The answer came from the secondary resolver (failover).
    var usedSecondary = false
    /// Set by the router: which route the query took.
    var route: DNSRouteInfo?
}
protocol DNSUpstream: Sendable {
    /// Must return a response whose transaction ID and question match `query`, or throw.
    func resolve(_ query: Data) async throws -> DNSUpstreamAnswer
    /// The same for a program that may be macOS's window for the login page of a Wi-Fi (`WiFiLogin`).
    func resolve(_ query: Data, forLoginWindow: Bool) async throws -> DNSUpstreamAnswer
}
extension DNSUpstream {
    /// Only the router has several servers to choose from.
    func resolve(_ query: Data, forLoginWindow: Bool) async throws -> DNSUpstreamAnswer { try await resolve(query) }
}

/// Production upstream: the resolver package's primary/secondary race over UDP/TCP/DoT/DoH/DoQ.
struct ResolverUpstream: DNSUpstream {
    let resolver: FailoverResolver
    let primary: ResolverEndpoint
    let secondary: ResolverEndpoint?
    let timeout: TimeInterval
    /// `transport` is shared by every upstream the provider builds, so DoH connections are reused across them; nil builds one on `clock`.
    init(
        primary: ResolverEndpoint, secondary: ResolverEndpoint?, secondaryDelay: TimeInterval, timeout: TimeInterval, clock: any WallClock = SystemClock(),
        transport: (any DNSExchangeTransport)? = nil
    ) throws {
        resolver = try FailoverResolver(transport: transport ?? NetworkDNSTransport(clock: clock), secondaryDelay: secondaryDelay, clock: clock)
        self.primary = primary
        self.secondary = secondary
        self.timeout = timeout
    }
    func resolve(_ query: Data) async throws -> DNSUpstreamAnswer {
        let result = try await resolver.resolve(query, primary: primary, secondary: secondary, timeout: timeout)
        return DNSUpstreamAnswer(response: result.response, endpoint: result.endpoint, usedSecondary: result.usedSecondary)
    }
}
