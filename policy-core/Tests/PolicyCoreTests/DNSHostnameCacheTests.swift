import Foundation
import Testing
@testable import PolicyCore

@MainActor
struct DNSHostnameCacheTests {
    let now = Date(timeIntervalSince1970: 1000)
    func scope(_ process: String = "pid-10-start-100", network: String = "network-a", user: UInt32 = 501) throws -> DNSObservationScope {
        try DNSObservationScope(processInstanceID: process, userID: user, networkID: network)
    }
    func resolver(_ ip: String = "192.0.2.53") throws -> DNSResolverEndpoint { try DNSResolverEndpoint(address: ip) }
    func observe(_ cache: DNSHostnameCache, query: Data = DNSFixture.query(), response: Data, scope: DNSObservationScope, at date: Date, isRetold: Bool = false)
        async throws -> DNSObservationOutcome
    {
        let server = try resolver()
        let token = try await cache.registerQuery(query, scope: scope, resolver: server, at: date)
        return try await cache.observeResponse(response, for: token, scope: scope, resolver: server, at: date, isRetold: isRetold)
    }
    @Test("an answer is kept with its CNAME chain, provenance and TTL and only for its own scope")
    func anAnswerIsKeptWithItsCNAMEChainProvenanceAndTTLAndOnlyForItsOwnScope() async throws {
        let cache = try DNSHostnameCache()
        let owner = try scope()
        let response = DNSFixture.response(
            answers: [
                .init(owner: "app.example", ttl: 10, value: .cname("edge.example")),
                .init(owner: "edge.example", ttl: 120, value: .a([203, 0, 113, 10])),
                .init(owner: "unrelated.example", ttl: 120, value: .a([203, 0, 113, 11]))
            ], additionals: [.init(owner: "injected.example", ttl: 120, value: .a([203, 0, 113, 12]))])
        _ = try await observe(cache, response: response, scope: owner, at: now)
        let names = try await cache.names(for: "203.0.113.10", scope: owner, at: now)
        #expect(names.map(\.hostname) == ["app.example", "edge.example"])
        #expect(names[0].expiresAt == now.addingTimeInterval(10))
        #expect(names[0].provenance.querySHA256.count == 64)
        #expect(names[0].provenance.responseSHA256.count == 64)
        #expect(names[0].cnameChain == ["app.example", "edge.example"])
        for otherScope in [try scope("other-process"), try scope(network: "other-network"), try scope(user: 502)] {
            let absent = try await cache.names(for: "203.0.113.10", scope: otherScope, at: now)
            #expect(absent.isEmpty)
        }
        let unrelated = try await cache.names(for: "203.0.113.11", scope: owner, at: now)
        let injected = try await cache.names(for: "203.0.113.12", scope: owner, at: now)
        let expired = try await cache.names(for: "203.0.113.10", scope: owner, at: now.addingTimeInterval(10))
        #expect(unrelated.isEmpty)
        #expect(injected.isEmpty)
        #expect(expired.isEmpty)
    }
    @Test("a response that does not match its query is refused and the query stays pending")
    func aResponseThatDoesNotMatchItsQueryIsRefusedAndTheQueryStaysPending() async throws {
        let cache = try DNSHostnameCache()
        let owner = try scope()
        let server = try resolver()
        let token = try await cache.registerQuery(DNSFixture.query(), scope: owner, resolver: server, at: now)
        let response = DNSFixture.response(answers: [.init(owner: "app.example", ttl: 30, value: .a([203, 0, 113, 1]))])
        await #expect(throws: DNSCacheError.scopeMismatch, "Scope mismatch") {
            _ = try await cache.observeResponse(response, for: token, scope: try scope("other"), resolver: server, at: now)
        }
        await #expect(throws: DNSCacheError.resolverMismatch, "Resolver mismatch") {
            _ = try await cache.observeResponse(response, for: token, scope: owner, resolver: try resolver("192.0.2.54"), at: now)
        }
        await #expect(throws: DNSCacheError.transactionMismatch, "Transaction mismatch") {
            _ = try await cache.observeResponse(DNSFixture.response(id: 9), for: token, scope: owner, resolver: server, at: now)
        }
        await #expect(throws: DNSCacheError.questionMismatch, "Question mismatch") {
            _ = try await cache.observeResponse(DNSFixture.response("other.example"), for: token, scope: owner, resolver: server, at: now)
        }
        let duplicateOPT = DNSFixture.response(additionals: [
            .init(owner: "", ttl: 0, value: .opaque(type: 41, bytes: [])), .init(owner: "", ttl: 0, value: .opaque(type: 41, bytes: []))
        ])
        await #expect(throws: DNSCacheError.invalidResponse, "Duplicate EDNS OPT") {
            _ = try await cache.observeResponse(duplicateOPT, for: token, scope: owner, resolver: server, at: now)
        }
        let contradictory = DNSFixture.response(code: 3, answers: [.init(owner: "app.example", ttl: 30, value: .a([203, 0, 113, 1]))])
        await #expect(throws: DNSCacheError.invalidResponse, "NXDOMAIN cannot supply final address") {
            _ = try await cache.observeResponse(contradictory, for: token, scope: owner, resolver: server, at: now)
        }
        _ = try await cache.observeResponse(response, for: token, scope: owner, resolver: server, at: now)
        await #expect(throws: DNSCacheError.unknownQuery, "Replay must fail") {
            _ = try await cache.observeResponse(response, for: token, scope: owner, resolver: server, at: now)
        }
    }
    @Test("a rebound name replaces its old address, a zero TTL is not kept and a flush clears one scope or all")
    func aReboundNameReplacesItsOldAddressAZeroTTLIsNotKeptAndAFlushClearsOneScopeOrAll() async throws {
        let cache = try DNSHostnameCache()
        let owner = try scope()
        let other = try scope("other")
        let first = DNSFixture.response(answers: [.init(owner: "app.example", ttl: 30, value: .a([203, 0, 113, 1]))])
        let second = DNSFixture.response(answers: [.init(owner: "app.example", ttl: 30, value: .a([203, 0, 113, 2]))])
        _ = try await observe(cache, response: first, scope: owner, at: now)
        _ = try await observe(cache, response: first, scope: other, at: now)
        _ = try await observe(cache, response: second, scope: owner, at: now.addingTimeInterval(1))
        let old = try await cache.names(for: "203.0.113.1", scope: owner, at: now.addingTimeInterval(1))
        #expect(old.isEmpty)
        let rebound = try await cache.names(for: "203.0.113.2", scope: owner, at: now.addingTimeInterval(1))
        #expect(rebound.count == 1)
        let zero = DNSFixture.response(answers: [.init(owner: "app.example", ttl: 0, value: .a([203, 0, 113, 2]))])
        _ = try await observe(cache, response: zero, scope: owner, at: now.addingTimeInterval(2))
        let zeroNames = try await cache.names(for: "203.0.113.2", scope: owner, at: now.addingTimeInterval(2))
        #expect(zeroNames.isEmpty)
        await cache.flush(scope: owner)
        let otherNames = try await cache.names(for: "203.0.113.1", scope: other, at: now.addingTimeInterval(2))
        #expect(otherNames.count == 1)
        await cache.flush()
        let cleared = try await cache.names(for: "203.0.113.1", scope: other, at: now.addingTimeInterval(2))
        #expect(cleared.isEmpty)
    }
    @Test("a negative answer is reported by its kind, and one without a covering SOA is not cacheable")
    func aNegativeAnswerIsReportedByItsKindAndOneWithoutACoveringSOAIsNotCacheable() async throws {
        let cache = try DNSHostnameCache()
        let owner = try scope()
        let soa = DNSFixture.Record(owner: "example", ttl: 100, value: .soa(zone: "example", minimum: 30))
        let nameError = try await observe(cache, response: DNSFixture.response(code: 3, authorities: [soa]), scope: owner, at: now)
        guard case .negative(.nameError) = nameError else {
            Issue.record("expected a name error, got \(nameError)")
            return
        }
        let noData = try await observe(cache, response: DNSFixture.response(authorities: [soa]), scope: owner, at: now)
        guard case .negative(.noData) = noData else {
            Issue.record("expected no data, got \(noData)")
            return
        }
        let unrelatedSOA = DNSFixture.Record(owner: "unrelated", ttl: 50, value: .soa(zone: "unrelated", minimum: 30))
        let uncovered = try await observe(
            cache, query: DNSFixture.query("new.example"), response: DNSFixture.response("new.example", code: 3, authorities: [unrelatedSOA]), scope: owner,
            at: now)
        guard case .uncacheable = uncovered else {
            Issue.record("expected uncacheable, got \(uncovered)")
            return
        }
    }
    @Test("a CNAME loop, an ambiguous CNAME, a late response and a full pending list are refused")
    func aCNAMELoopAnAmbiguousCNAMEALateResponseAndAFullPendingListAreRefused() async throws {
        let cache = try DNSHostnameCache(queryTimeout: 2, maximumPending: 1)
        let owner = try scope()
        let server = try resolver()
        let token = try await cache.registerQuery(DNSFixture.query(), scope: owner, resolver: server, at: now)
        await #expect(throws: DNSCacheError.pendingCapacity, "Capacity bound") {
            _ = try await cache.registerQuery(DNSFixture.query(), scope: owner, resolver: server, at: now)
        }
        let loop = DNSFixture.response(answers: [.init(owner: "app.example", ttl: 30, value: .cname("app.example"))])
        await #expect(throws: DNSCacheError.cnameLoop, "CNAME cycle") {
            _ = try await cache.observeResponse(loop, for: token, scope: owner, resolver: server, at: now)
        }
        let ambiguous = DNSFixture.response(answers: [
            .init(owner: "app.example", ttl: 30, value: .cname("a.example")), .init(owner: "app.example", ttl: 30, value: .cname("b.example"))
        ])
        await #expect(throws: DNSCacheError.ambiguousCNAME, "Ambiguous CNAME") {
            _ = try await cache.observeResponse(ambiguous, for: token, scope: owner, resolver: server, at: now)
        }
        await #expect(throws: DNSCacheError.expiredQuery, "Expired transaction") {
            _ = try await cache.observeResponse(DNSFixture.response(), for: token, scope: owner, resolver: server, at: now.addingTimeInterval(2))
        }
        _ = try await cache.registerQuery(DNSFixture.query(), scope: owner, resolver: server, at: now.addingTimeInterval(3))
    }
    @Test("an IPv6 address is found in canonical form and a positive TTL is capped")
    func anIPv6AddressIsFoundInCanonicalFormAndAPositiveTTLIsCapped() async throws {
        let cache = try DNSHostnameCache(positiveTTLMaximum: 5)
        let owner = try scope()
        let response = DNSFixture.response(
            type: 28, answers: [.init(owner: "app.example", ttl: 100, value: .aaaa([0x20, 1, 0x0d, 0xb8] + [UInt8](repeating: 0, count: 11) + [1]))])
        _ = try await observe(cache, query: DNSFixture.query(type: 28), response: response, scope: owner, at: now)
        let names = try await cache.names(for: "2001:0db8:0:0:0:0:0:1", scope: owner, at: now)
        #expect(names.first?.hostname == "app.example")
        #expect(names.first?.expiresAt == now.addingTimeInterval(5))
    }
    /// Some servers answer with an alias such as `edge-.cdn.example`. macOS connects all the same, so the address still belongs to the name asked for.
    @Test("an alias that is no usable hostname is left out of the names, and the address keeps the name that was asked for")
    func anAliasThatIsNoHostnameDoesNotLoseTheNameAskedFor() async throws {
        let cache = try DNSHostnameCache()
        let owner = try scope()
        let alias = DNSFixture.Record(owner: "app.example", ttl: 60, value: .cname("edge-.cdn.example"))
        let response = DNSFixture.response(answers: [
            alias, .init(owner: "edge-.cdn.example", ttl: 60, value: .cname("node.cdn.example")),
            .init(owner: "node.cdn.example", ttl: 60, value: .a([192, 0, 2, 5])), .init(owner: "other-.cdn.example", ttl: 60, value: .a([192, 0, 2, 6]))
        ])
        _ = try await observe(cache, response: response, scope: owner, at: now)
        let names = try await cache.names(for: "192.0.2.5", scope: owner, at: now)
        #expect(names.map(\.hostname) == ["app.example", "node.cdn.example"])
        #expect(names.first?.cnameChain == ["app.example", "node.cdn.example"])
        let outside = try await cache.names(for: "192.0.2.6", scope: owner, at: now)
        #expect(outside.isEmpty, "an address of a name outside the chain")
        let loop = DNSFixture.response(answers: [alias, .init(owner: "edge-.cdn.example", ttl: 60, value: .cname("app.example"))])
        await #expect(throws: DNSCacheError.cnameLoop) { _ = try await observe(cache, response: loop, scope: owner, at: now) }
    }
    /// BUG-CORE-07: a hostname with an underscore (a query name, a CNAME target) becomes a verified hostname like any other.
    @Test("a hostname with an underscore is attributed")
    func aHostnameWithAnUnderscoreIsAttributed() async throws {
        let cache = try DNSHostnameCache()
        let owner = try scope()
        let response = DNSFixture.response(
            "my_service.example.com",
            answers: [
                .init(owner: "my_service.example.com", ttl: 60, value: .cname("_edge.example.net")),
                .init(owner: "_edge.example.net", ttl: 60, value: .a([203, 0, 113, 7]))
            ])
        _ = try await observe(cache, query: DNSFixture.query("my_service.example.com"), response: response, scope: owner, at: now)
        let names = try await cache.names(for: "203.0.113.7", scope: owner, at: now)
        #expect(names.map(\.hostname) == ["_edge.example.net", "my_service.example.com"])
        #expect(DNSName(labels: [Data("-bad".utf8)]).canonicalHostname == nil, "the hyphen rules stay")
        #expect(DNSName(labels: [Data("a b".utf8)]).canonicalHostname == nil, "other characters stay refused")
    }
    /// BUG-CORE-05: an address the resolver returned in IPv4-mapped form is found by the dotted address and the mapped one alike.
    @Test("a mapped address in a response is found in either form", arguments: ["203.0.113.9", "::ffff:203.0.113.9"])
    func mappedAddressInAResponseIsFoundInEitherForm(address: String) async throws {
        let cache = try DNSHostnameCache()
        let owner = try scope()
        let mapped = [UInt8](repeating: 0, count: 10) + [0xff, 0xff, 203, 0, 113, 9]
        let response = DNSFixture.response(type: 28, answers: [.init(owner: "app.example", ttl: 60, value: .aaaa(mapped))])
        _ = try await observe(cache, query: DNSFixture.query(type: 28), response: response, scope: owner, at: now)
        let names = try await cache.names(for: address, scope: owner, at: now)
        #expect(names.first?.hostname == "app.example")
    }
    @Test("a negative answer supersedes a positive one and the attribution budget is enforced")
    func aNegativeAnswerSupersedesAPositiveOneAndTheAttributionBudgetIsEnforced() async throws {
        let owner = try scope()
        let cache = try DNSHostnameCache(maximumOrigins: 1, maximumAttributions: 2)
        let positive = DNSFixture.response(answers: [.init(owner: "app.example", ttl: 100, value: .a([203, 0, 113, 1]))])
        _ = try await observe(cache, response: positive, scope: owner, at: now)
        let soa = DNSFixture.Record(owner: "example", ttl: 100, value: .soa(zone: "example", minimum: 100))
        _ = try await observe(cache, response: DNSFixture.response(code: 3, authorities: [soa]), scope: owner, at: now.addingTimeInterval(1))
        let oldPositive = try await cache.names(for: "203.0.113.1", scope: owner, at: now.addingTimeInterval(1))
        #expect(oldPositive.isEmpty)
        _ = try await observe(cache, response: DNSFixture.response(authorities: [soa]), scope: owner, at: now.addingTimeInterval(2))
        _ = try await observe(
            cache, query: DNSFixture.query("other.example"),
            response: DNSFixture.response("other.example", answers: [.init(owner: "other.example", ttl: 100, value: .a([203, 0, 113, 2]))]), scope: owner,
            at: now.addingTimeInterval(3))
        let future = try await cache.names(for: "203.0.113.2", scope: owner, at: now.addingTimeInterval(2))
        #expect(future.isEmpty)
        // A negative answer takes room among the origins like a positive one.
        let other = DNSFixture.response("gone.example", code: 3, authorities: [soa])
        _ = try await observe(cache, query: DNSFixture.query("gone.example"), response: other, scope: owner, at: now.addingTimeInterval(4))
        let pushedOut = try await cache.names(for: "203.0.113.2", scope: owner, at: now.addingTimeInterval(4))
        #expect(pushedOut.isEmpty)
        let tiny = try DNSHostnameCache(maximumAttributions: 1)
        let chain = DNSFixture.response(answers: [
            .init(owner: "app.example", ttl: 30, value: .cname("edge.example")), .init(owner: "edge.example", ttl: 30, value: .a([203, 0, 113, 3]))
        ])
        await #expect(throws: DNSCacheError.attributionCapacity, "Attribution expansion must be bounded") {
            _ = try await observe(tiny, response: chain, scope: owner, at: now)
        }
        let noPartial = try await tiny.names(for: "203.0.113.3", scope: owner, at: now)
        #expect(noPartial.isEmpty)
    }
    @Test("an RRset expires with its minimum TTL and duplicates are merged")
    func anRRsetExpiresWithItsMinimumTTLAndDuplicatesAreMerged() async throws {
        let cache = try DNSHostnameCache()
        let owner = try scope()
        let duplicated = DNSFixture.response(answers: [
            .init(owner: "app.example", ttl: 30, value: .a([203, 0, 113, 1])), .init(owner: "app.example", ttl: 10, value: .a([203, 0, 113, 1]))
        ])
        _ = try await observe(cache, response: duplicated, scope: owner, at: now)
        let names = try await cache.names(for: "203.0.113.1", scope: owner, at: now)
        #expect(names.count == 1)
        #expect(names.first?.expiresAt == now.addingTimeInterval(10))
        let zeroRRset = DNSFixture.response(answers: [
            .init(owner: "app.example", ttl: 30, value: .a([203, 0, 113, 1])), .init(owner: "app.example", ttl: 0, value: .a([203, 0, 113, 2]))
        ])
        _ = try await observe(cache, response: zeroRRset, scope: owner, at: now.addingTimeInterval(1))
        let cleared = try await cache.names(for: "203.0.113.1", scope: owner, at: now.addingTimeInterval(1))
        #expect(cleared.isEmpty)
    }

    /// Pins invariants.md N27: the default bounds are a 10 s query lifetime, a positive TTL cap of 86,400 s and 1,024 pending queries.
    @Test("the default bounds are ten seconds, one day and a thousand pending queries")
    func theDefaultBoundsAreTenSecondsOneDayAndAThousandPendingQueries() async throws {
        let owner = try scope()
        let server = try resolver()
        let capped = try DNSHostnameCache()
        let response = DNSFixture.response(answers: [.init(owner: "app.example", ttl: 200_000, value: .a([203, 0, 113, 1]))])
        _ = try await observe(capped, response: response, scope: owner, at: now)
        let names = try await capped.names(for: "203.0.113.1", scope: owner, at: now)
        #expect(names.first?.expiresAt == now.addingTimeInterval(86_400))

        let timed = try DNSHostnameCache()
        let late = try await timed.registerQuery(DNSFixture.query(), scope: owner, resolver: server, at: now)
        await #expect(throws: DNSCacheError.expiredQuery, "a response 10 s after the query is too late") {
            _ = try await timed.observeResponse(DNSFixture.response(), for: late, scope: owner, resolver: server, at: now.addingTimeInterval(10))
        }
        let inTime = try await timed.registerQuery(DNSFixture.query(), scope: owner, resolver: server, at: now)
        _ = try await timed.observeResponse(response, for: inTime, scope: owner, resolver: server, at: now.addingTimeInterval(9.9))

        let full = try DNSHostnameCache()
        for _ in 0..<1024 { _ = try await full.registerQuery(DNSFixture.query(), scope: owner, resolver: server, at: now) }
        await #expect(throws: DNSCacheError.pendingCapacity, "the 1,025th pending query is refused") {
            _ = try await full.registerQuery(DNSFixture.query(), scope: owner, resolver: server, at: now)
        }
    }
    @Test("a cache binds answers to a named resolver")
    func aCacheBindsAnswersToANamedResolver() async throws {
        let cache = try DNSHostnameCache()
        let owner = try DNSObservationScope(processInstanceID: "pid-1", userID: 501, networkID: "net")
        let now = Date(timeIntervalSince1970: 1000)
        let named = try DNSResolverEndpoint(serverName: "dot.example", port: 853, transport: .tls)
        let token = try await cache.registerQuery(DNSFixture.query(), scope: owner, resolver: named, at: now)
        let response = DNSFixture.response(answers: [.init(owner: "app.example", ttl: 30, value: .a([203, 0, 113, 1]))])
        await #expect(throws: DNSCacheError.resolverMismatch, "placeholder is a different resolver") {
            _ = try await cache.observeResponse(
                response, for: token, scope: owner, resolver: try DNSResolverEndpoint(address: "0.0.0.0", port: 853, transport: .tls), at: now)
        }
        await #expect(throws: DNSCacheError.resolverMismatch, "other name") {
            _ = try await cache.observeResponse(
                response, for: token, scope: owner, resolver: try DNSResolverEndpoint(serverName: "other.example", port: 853, transport: .tls), at: now)
        }
        _ = try await cache.observeResponse(response, for: token, scope: owner, resolver: named, at: now)
        let names = try await cache.names(for: "203.0.113.1", scope: owner, at: now)
        #expect(names.first?.provenance.resolver.serverName == "dot.example")
    }
}
