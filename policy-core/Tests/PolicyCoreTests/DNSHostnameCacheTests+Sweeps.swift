import Foundation
import Testing

@testable import PolicyCore

/// The cache sweeps expired entries out only now and then, and keeps an address index beside them: neither may show in an answer.
extension DNSHostnameCacheTests {
    @Test("an expired answer is never returned, though expired entries are swept out only every ten seconds")
    func anExpiredAnswerIsNeverReturnedBetweenSweeps() async throws {
        let cache = try DNSHostnameCache()
        let owner = try scope()
        let address: [UInt8] = [203, 0, 113, 40]
        _ = try await observe(cache, response: DNSFixture.response(answers: [.init(owner: "app.example", ttl: 3, value: .a(address))]), scope: owner, at: now)
        #expect(try await cache.names(for: "203.0.113.40", scope: owner, at: now.addingTimeInterval(1)).map(\.hostname) == ["app.example"])
        // A sweep ran at `now`; the next is not due, so the entry is still held.
        #expect(try await cache.names(for: "203.0.113.40", scope: owner, at: now.addingTimeInterval(4)).isEmpty)
        let nameError = DNSFixture.response(
            "gone.example", code: 3, authorities: [.init(owner: "example", ttl: 3, value: .soa(zone: "example", minimum: 3))])
        _ = try await observe(cache, query: DNSFixture.query("gone.example"), response: nameError, scope: owner, at: now.addingTimeInterval(4))
        #expect(await cache.negativeResult(forHostname: "gone.example", type: 1, scope: owner, at: now.addingTimeInterval(5)) != nil)
        #expect(await cache.negativeResult(forHostname: "gone.example", type: 1, scope: owner, at: now.addingTimeInterval(8)) == nil)
    }
    @Test("an address shared by several names keeps the others when one is rebound, denied or flushed")
    func aSharedAddressKeepsTheOtherNames() async throws {
        let cache = try DNSHostnameCache()
        let owner = try scope()
        let other = try scope("other-process")
        let shared: [UInt8] = [203, 0, 113, 50]
        func answer(_ name: String, _ address: [UInt8], scope: DNSObservationScope) async throws {
            _ = try await observe(
                cache, query: DNSFixture.query(name),
                response: DNSFixture.response(name, answers: [.init(owner: name, ttl: 300, value: .a(address))]), scope: scope, at: now
            )
        }
        func names(_ scope: DNSObservationScope) async throws -> [String] {
            try await cache.names(for: "203.0.113.50", scope: scope, at: now).map(\.hostname)
        }
        for name in ["a.example", "b.example", "c.example"] { try await answer(name, shared, scope: owner) }
        try await answer("a.example", shared, scope: other)
        #expect(try await names(owner) == ["a.example", "b.example", "c.example"])
        try await answer("a.example", [203, 0, 113, 51], scope: owner)
        #expect(try await names(owner) == ["b.example", "c.example"])
        let gone = DNSFixture.response(
            "b.example", code: 3, authorities: [.init(owner: "example", ttl: 30, value: .soa(zone: "example", minimum: 30))])
        _ = try await observe(cache, query: DNSFixture.query("b.example"), response: gone, scope: owner, at: now)
        #expect(try await names(owner) == ["c.example"])
        #expect(try await names(other) == ["a.example"])
        await cache.flush(scope: owner)
        #expect(try await names(owner).isEmpty)
        #expect(try await names(other) == ["a.example"])
    }
}
