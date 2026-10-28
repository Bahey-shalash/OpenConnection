import Foundation
import XCTest
@testable import PolicyCore

@MainActor
final class DNSNamedResolverCacheTests: XCTestCase {
    func testCacheBindsAnswersToANamedResolver() async throws {
        let cache = try DNSHostnameCache()
        let owner = try DNSObservationScope(processInstanceID: "pid-1", userID: 501, networkID: "net")
        let now = Date(timeIntervalSince1970: 1000)
        let named = try DNSResolverEndpoint(serverName: "dot.example", port: 853, transport: .tls)
        let token = try await cache.registerQuery(DNSFixture.query(), scope: owner, resolver: named, at: now)
        let response = DNSFixture.response(answers: [.init(owner: "app.example", ttl: 30, value: .a([203, 0, 113, 1]))])
        do {
            _ = try await cache.observeResponse(
                response, for: token, scope: owner, resolver: try DNSResolverEndpoint(address: "0.0.0.0", port: 853, transport: .tls), at: now)
            XCTFail("placeholder is a different resolver")
        } catch DNSCacheError.resolverMismatch {}
        do {
            _ = try await cache.observeResponse(
                response, for: token, scope: owner, resolver: try DNSResolverEndpoint(serverName: "other.example", port: 853, transport: .tls), at: now)
            XCTFail("other name")
        } catch DNSCacheError.resolverMismatch {}
        _ = try await cache.observeResponse(response, for: token, scope: owner, resolver: named, at: now)
        let names = try await cache.names(for: "203.0.113.1", scope: owner, at: now)
        XCTAssertEqual(names.first?.provenance.resolver.serverName, "dot.example")
    }
}
