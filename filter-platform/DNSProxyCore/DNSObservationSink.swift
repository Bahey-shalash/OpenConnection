import Foundation
import DNSResolver

/// One completed exchange exactly as the client saw it.
public struct DNSExchangeObservation: Sendable {
    public let appAuditToken: Data
    public let query: Data
    public let response: Data
    public let resolver: ResolverEndpoint

    public init(appAuditToken: Data, query: Data, response: Data, resolver: ResolverEndpoint) {
        self.appAuditToken = appAuditToken
        self.query = query
        self.response = response
        self.resolver = resolver
    }
}
public protocol DNSObservationSink: Sendable {
    /// Returns whether the observation was accepted. The handler stops waiting at its deadline and cancels the task.
    func record(_ observation: DNSExchangeObservation) async -> Bool
}
