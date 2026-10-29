import XCTest
import Foundation
import DNSResolver
@testable import DNSProxyCore
@testable import FilterPlatform

/// A query that takes the system route (encryption off) is still observed and attributed (N21).
final class DNSEncryptionOffAttributionTests: XCTestCase {
    private let system = try! ResolverEndpoint(kind: .udp, host: "198.51.100.1")
    private let encrypted = try! ResolverEndpoint(kind: .tls, host: "192.0.2.10", serverName: "dot.example")
    private let token = Data(repeating: 9, count: 32)

    /// Pins invariants.md N21: with the active profile set to "encryption off" the sink still receives the exchange.
    func testQueriesOnTheSystemRouteAreStillAttributed() async throws {
        let table = DNSRoutingTable(base: .encrypted(primary: encrypted, secondary: nil), profiles: ["travel": .encryptionOff])
        let routes = RouteLog()
        let router = DNSRoutedUpstream(table: table, activeProfile: "travel", systemResolvers: (system, nil)) { primary, _ in
            routes.add(primary)
            return ScriptedUpstream.answering(33)
        }
        let sink = RecordingSink()
        let handler = DNSQueryHandler(upstream: router, sink: sink)
        let query = DNS.query("intranet.example", id: 0x1234)
        let answer = await handler.handle(query, channel: .datagram, appAuditToken: token)
        let reply = try XCTUnwrap(answer)
        XCTAssertEqual(DNS.rcode(reply), 0)
        XCTAssertEqual(routes.all, [system], "the query went to the system resolver, not the encrypted one")
        XCTAssertEqual(sink.observations.count, 1)
        XCTAssertEqual(sink.observations.first?.appAuditToken, token)
        XCTAssertEqual(sink.observations.first?.query, query)
        XCTAssertEqual(sink.observations.first?.response, reply)
    }
}

private final class RouteLog: @unchecked Sendable {
    private let lock = NSLock()
    private var routes: [ResolverEndpoint] = []
    func add(_ endpoint: ResolverEndpoint) { lock.withLock { routes.append(endpoint) } }
    var all: [ResolverEndpoint] { lock.withLock { routes } }
}
