import Foundation
import PolicyWire
import DNSResolver

// DNS dashboard and log producer. Original design; the vendor's equivalent is the network extension sending metrics and log
// entries to its daemon (private research notes section 2). Nothing here is stored: the collector keeps
// the last two minutes of query records in memory, and the reporter pushes snapshots and (on demand) log records to the service.
// Wire types and the service-side ring buffer are in ../../policy-service/Sources/PolicyService/DNSTelemetry.swift.

/// Where a route sent the query. Carried with the answer, or with the failure, so the telemetry can say which card it belongs to.
struct DNSRouteInfo: Equatable, Sendable {
    let reason: DNSRouteReason
    /// True for an exception server or the system resolver chosen by an exception or a "disable in profile" setting.
    let unencrypted: Bool
    let primary: ResolverEndpoint?
    let secondary: ResolverEndpoint?
}

/// An upstream failure that remembers its route. The handler unwraps it before deciding what the failure means.
struct DNSUpstreamFailure: Error {
    let underlying: any Error
    let route: DNSRouteInfo?
    static func unwrap(_ error: any Error) -> (error: any Error, route: DNSRouteInfo?) {
        if let failure = error as? DNSUpstreamFailure { return (failure.underlying, failure.route) }
        return (error, nil)
    }
}

/// Everything the handler learned about one query.
struct DNSQueryEvent: Sendable {
    var time: Date
    var duration: TimeInterval
    var token: Data?
    var name: String
    var queryType: String
    var channel: DNSChannel
    var outcome: DNSLogOutcome
    var route: DNSRouteInfo?
    var endpoint: ResolverEndpoint?
    var usedSecondary = false
    var responseCode: Int?
    var answerSummary: String?
    var message: String?
    /// For `.blocked`: the rule and group that blocked the name.
    var ruleID: String?
    var groupID: String?
}

protocol DNSTelemetryRecording: Sendable {
    func queryBegan()
    func queryEnded(_ event: DNSQueryEvent)
}
