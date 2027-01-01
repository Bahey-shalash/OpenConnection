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

    /// The answers kept from before a restart of the service are told again while new ones come in.
    @Test("an answer that is told again replaces an older one but not a newer one, whatever the two say", arguments: Kind.allCases, Kind.allCases)
    func anAnswerToldAgainReplacesOnlyAnOlderOne(first: Kind, second: Kind) async throws {
        let owner = try scope()
        for isNewer in [true, false] {
            let cache = try DNSHostnameCache()
            _ = try await observe(cache, response: first.answer(1), scope: owner, at: now)
            _ = try await observe(cache, response: second.answer(2), scope: owner, at: now.addingTimeInterval(isNewer ? 5 : -5), isRetold: true)
            let later = now.addingTimeInterval(6)
            #expect(try await cache.names(for: "203.0.113.1", scope: owner, at: later).count == (isNewer || first != .address ? 0 : 1))
            #expect(try await cache.names(for: "203.0.113.2", scope: owner, at: later).count == (isNewer && second == .address ? 1 : 0))
        }
    }
    @Test("a new answer counts after the clock was set back")
    func aNewAnswerCountsAfterTheClockWasSetBack() async throws {
        let cache = try DNSHostnameCache()
        let owner = try scope()
        let earlier = now.addingTimeInterval(-50)
        _ = try await observe(cache, response: Kind.address.answer(1), scope: owner, at: now)
        _ = try await observe(cache, response: Kind.address.answer(2), scope: owner, at: earlier)
        #expect(try await cache.names(for: "203.0.113.2", scope: owner, at: earlier).count == 1)
    }
    enum Kind: CaseIterable {
        case address, noAddress, noName
        func answer(_ last: UInt8) -> Data {
            let soa = DNSFixture.Record(owner: "example", ttl: 100, value: .soa(zone: "example", minimum: 100))
            return switch self {
            case .address: DNSFixture.response(answers: [.init(owner: "app.example", ttl: 100, value: .a([203, 0, 113, last]))])
            case .noAddress: DNSFixture.response(authorities: [soa])
            case .noName: DNSFixture.response(code: 3, authorities: [soa])
            }
        }
    }
}
