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
    /// Returns whether the observation was accepted. Must return promptly and honor task cancellation;
    /// the handler bounds the wait but cannot abandon a non-cooperative sink.
    func record(_ observation: DNSExchangeObservation) async -> Bool
}
