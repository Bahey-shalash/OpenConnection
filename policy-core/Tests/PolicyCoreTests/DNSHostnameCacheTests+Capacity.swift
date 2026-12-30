import Foundation
import Testing

@testable import PolicyCore

/// What one answer may take of the cache, and what goes when it is full.
extension DNSHostnameCacheTests {
    /// A 64 KB answer holds thousands of addresses, each kept once per alias: a few of them pushed out what every other program looked up.
    @Test("one answer adds 64 addresses at most")
    func oneAnswerAdds64AddressesAtMost() async throws {
        let owner = try scope()
        let cache = try DNSHostnameCache()
        let records = (0..<200).map { DNSFixture.Record(owner: "edge.example", ttl: 60, value: .a([198, 51, 100, UInt8($0)])) }
        let alias = DNSFixture.Record(owner: "app.example", ttl: 60, value: .cname("edge.example"))
        let outcome = try await observe(cache, response: DNSFixture.response(answers: [alias] + records), scope: owner, at: now)
        guard case .positive(_, let addresses) = outcome else {
            Issue.record("expected addresses")
            return
        }
        #expect(addresses == Set((0..<DNSHostnameCache.maximumAddressesPerAnswer).map { "198.51.100.\($0)" }))
        #expect(try await cache.names(for: "198.51.100.63", scope: owner, at: now).count == 2, "the name and its alias")
        #expect(try await cache.names(for: "198.51.100.64", scope: owner, at: now).isEmpty)
    }
    @Test("a full cache drops what expires first, and no more than it must")
    func aFullCacheDropsWhatExpiresFirst() async throws {
        let owner = try scope()
        let cache = try DNSHostnameCache(maximumAttributions: 4)
        for (index, ttl) in [40, 20, 30].enumerated() {
            let name = "site\(index).example"
            let answer = DNSFixture.Record(owner: name, ttl: UInt32(ttl), value: .a([203, 0, 113, UInt8(index)]))
            _ = try await observe(cache, query: DNSFixture.query(name), response: DNSFixture.response(name, answers: [answer]), scope: owner, at: now)
        }
        let three = (10..<13).map { DNSFixture.Record(owner: "app.example", ttl: 60, value: .a([203, 0, 113, UInt8($0)])) }
        _ = try await observe(cache, response: DNSFixture.response(answers: three), scope: owner, at: now)
        var left: [String] = []
        for index in 0..<3 { left += try await cache.names(for: "203.0.113.\(index)", scope: owner, at: now).map(\.hostname) }
        #expect(left == ["site0.example"])
        #expect(try await cache.names(for: "203.0.113.12", scope: owner, at: now).count == 1)
    }
}
