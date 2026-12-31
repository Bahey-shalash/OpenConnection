import Clocks
import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import ProcessIdentityBoundary
import ProcessIdentityTestSupport
import Testing

@testable import PolicyService

/// The observing process is resolved through the injected identity port: one it cannot find is refused, and one it scripts is
/// the scope of the names, without the real Security API.
struct DNSAttributionTests {
    private func envelope(
        _ token: Data, host: String = "app.example", answers: [DNSPacketFixture.Record]? = nil, transport: DNSResolverTransport = .udp,
        address: String? = "192.0.2.53"
    ) -> DNSObservationEnvelope {
        let query = DNSPacketFixture.query(host)
        let records = answers ?? [DNSPacketFixture.a(host, [192, 0, 2, 9])]
        return DNSObservationEnvelope(
            appAuditToken: token, query: query, response: DNSPacketFixture.response(to: query, answers: records), resolverHost: address ?? "dns.example",
            resolverAddress: address, resolverPort: 53, resolverTransport: transport)
    }

    /// The observing process is resolved through the injected identity port: one it cannot find is refused, and one it scripts is
    /// the scope of the names, without the real Security API.
    @Test("observations are scoped by the injected resolver")
    func observationsAreScopedByTheInjectedResolver() async throws {
        let signing = FakeCodeSigning()
        let scripted = AuditTokenFixtures.synthetic(pid: 4_321, pidVersion: 7)
        signing.register(.developer(identifier: "org.example.browser", team: "TEAM123456"), auditToken: scripted)
        let dns = DNSAttributionService(
            cache: try DNSHostnameCache(), networkID: "test-net", identity: ProcessIdentityResolver(inspector: signing, clock: ManualClock()),
            clock: ManualClock())
        let unknown = AuditTokenFixtures.synthetic(pid: 4_322)
        await #expect(
            throws: IdentityResolutionError.guestLookupFailed(FakeCodeSigning.noSuchCode), "an observation from a process the port cannot find was recorded"
        ) {
            _ = try await dns.record(envelope(unknown))
        }
        _ = try await dns.record(envelope(scripted))
        let instance = "audit-token:" + scripted.base64EncodedString()
        let names = await dns.verifiedHostnames(forAddress: "192.0.2.9", processInstanceID: instance, userID: 0)
        #expect(names == ["app.example"])
    }

    /// A refused answer kept its place for ten seconds, so a program with about a hundred such lookups a second left no name to anyone.
    @Test("a refused answer leaves its place to the next lookup")
    func aRefusedAnswerLeavesItsPlace() async throws {
        let signing = FakeCodeSigning()
        let observer = AuditTokenFixtures.synthetic(pid: 4_321, pidVersion: 7)
        signing.register(.developer(identifier: "org.example.browser", team: "TEAM123456"), auditToken: observer)
        let clock = ManualClock()
        let dns = DNSAttributionService(
            cache: try DNSHostnameCache(maximumPending: 1), identity: ProcessIdentityResolver(inspector: signing, clock: clock), clock: clock)
        let good = envelope(observer)
        let other = DNSPacketFixture.query("other.example")
        let refused = DNSObservationEnvelope(
            appAuditToken: observer, query: good.query, response: DNSPacketFixture.response(to: other, answers: []), resolverHost: "192.0.2.53",
            resolverAddress: "192.0.2.53", resolverPort: 53, resolverTransport: .udp)
        await #expect(throws: DNSCacheError.questionMismatch) { try await dns.record(refused) }
        _ = try await dns.record(good)
        let names = await dns.verifiedHostnames(forAddress: "192.0.2.9", processInstanceID: "audit-token:" + observer.base64EncodedString(), userID: 0)
        #expect(names == ["app.example"])
    }

    /// Found in the test VM: macOS answers from a cache all programs share, so the program that connects is rarely the one whose lookup
    /// was seen, and an allow rule for a site never applied to it.
    @Test("a lookup by any program confirms the name macOS reports for a connection, for that address and for a day")
    func aLookupByAnyProgramConfirmsTheReportedName() async throws {
        let signing = FakeCodeSigning()
        let observer = AuditTokenFixtures.synthetic(pid: 4_321, pidVersion: 7)
        signing.register(.developer(identifier: "org.example.browser", team: "TEAM123456"), auditToken: observer)
        let clock = ManualClock()
        let dns = DNSAttributionService(cache: try DNSHostnameCache(), identity: ProcessIdentityResolver(inspector: signing, clock: clock), clock: clock)
        _ = try await dns.record(envelope(observer, host: "a.example"))
        _ = try await dns.record(envelope(observer, host: "b.example"))
        func names(_ asserted: String?, _ address: String = "192.0.2.9", _ instance: String? = "audit-token:other") async -> [String]? {
            await dns.verifiedHostnames(forAddress: address, processInstanceID: instance, userID: 501, assertedName: asserted)
        }
        #expect(await names("a.example") == ["a.example"])
        #expect(await names("A.Example.", "192.0.2.9", nil) == ["a.example"], "any spelling, and a program without an instance")
        #expect(await names("claimed.example") == nil, "a name nobody looked up stays unverified")
        #expect(await names("a.example", "192.0.2.10") == nil, "another address of that name was not seen")
        #expect(await names(nil, "192.0.2.9", "audit-token:new") == nil, "without a reported name, another program's lookups say nothing")
        let own = "audit-token:" + observer.base64EncodedString()
        let mine = await dns.verifiedHostnames(forAddress: "192.0.2.9", processInstanceID: own, userID: 0, assertedName: "b.example")
        #expect(mine == ["b.example"], "on a shared address the reported name says which one was meant")
        clock.advance(by: NameConfirmations.lifetime)
        #expect(await names("a.example") == nil)
    }

    /// Found in the test VM: macOS names a connection for about 45 seconds after the lookup. A program that connects again later came with
    /// the bare address, was asked about again, and its rules for the site no longer applied.
    @Test("a program that connects again later keeps the names macOS reported for it before")
    func aProgramThatConnectsAgainKeepsItsNames() async throws {
        let signing = FakeCodeSigning()
        let observer = AuditTokenFixtures.synthetic(pid: 4_321, pidVersion: 7)
        signing.register(.developer(identifier: "org.example.browser", team: "TEAM123456"), auditToken: observer)
        let clock = ManualClock()
        let dns = DNSAttributionService(cache: try DNSHostnameCache(), identity: ProcessIdentityResolver(inspector: signing, clock: clock), clock: clock)
        let both = [DNSPacketFixture.a("a.example", [192, 0, 2, 9]), DNSPacketFixture.a("a.example", [192, 0, 2, 10])]
        _ = try await dns.record(envelope(observer, host: "a.example", answers: both))
        _ = try await dns.record(envelope(observer, host: "b.example"))
        func names(_ asserted: String?, _ address: String = "192.0.2.9", helper: String? = "audit-token:curl") async -> [String]? {
            await dns.verifiedHostnames(
                forAddress: address, processInstanceID: "audit-token:terminal", helperInstanceID: helper, userID: 501, assertedName: asserted)
        }
        func suspected(_ transport: Transport = .tcp, helper: String? = "audit-token:curl") async -> [String] {
            await dns.suspectedHostnames(
                forAddress: "192.0.2.9", processInstanceID: "audit-token:terminal", helperInstanceID: helper, transport: transport)
        }
        #expect(await names(nil) == nil, "it has used no name yet")
        #expect(await names("a.example") == ["a.example"])
        clock.advance(by: 3_600)
        #expect(await names(nil) == nil, "it may mean the other site at this address")
        #expect(await suspected() == ["a.example"], "not the other site, which it never used")
        #expect(await Set(suspected(.udp)) == ["a.example", "b.example"], "one UDP socket serves many servers")
        #expect(await Set(suspected(helper: "audit-token:git")) == ["a.example", "b.example"], "another tool of the same terminal")
        #expect(await names(nil, "192.0.2.10") == ["a.example"], "the site has its other address for itself")
        #expect(await names(nil, "192.0.2.11") == nil, "nobody saw the site lead there")
        #expect(await names("claimed.example") == nil, "what macOS says now goes first")
        #expect(await names(nil, "192.0.2.10", helper: "audit-token:git") == nil, "another tool of the same terminal")
        #expect(await names("b.example") == ["b.example"])
        #expect(await suspected() == ["a.example", "b.example"], "both were used here, so neither can be told apart")
        await dns.flush()
        #expect(await names(nil, "192.0.2.10") == nil)
        #expect(await suspected().isEmpty)
    }

    /// Found in the test VM with www.iana.org: the resolver answered with the alias alone, macOS asked for the name behind it, and the
    /// allowed site stayed blocked in Block mode.
    @Test("a name is confirmed when its alias and the address behind it were looked up separately, also with a zero lifetime")
    func aliasLookedUpSeparatelyConfirmsTheName() async throws {
        let signing = FakeCodeSigning()
        let observer = AuditTokenFixtures.synthetic(pid: 4_321, pidVersion: 7)
        signing.register(.developer(identifier: "org.example.browser", team: "TEAM123456"), auditToken: observer)
        let clock = ManualClock()
        let dns = DNSAttributionService(cache: try DNSHostnameCache(), identity: ProcessIdentityResolver(inspector: signing, clock: clock), clock: clock)
        let alias = try await dns.record(envelope(observer, host: "www.example", answers: [DNSPacketFixture.cname("www.example", "edge.cdn.example")]))
        guard case .alias(let chain) = alias else {
            Issue.record("expected the alias outcome, got \(alias)")
            return
        }
        #expect(chain == ["www.example", "edge.cdn.example"])
        let answer = [DNSPacketFixture.a("edge.cdn.example", [192, 0, 2, 9], ttl: 0)]
        _ = try await dns.record(envelope(observer, host: "edge.cdn.example", answers: answer))
        let names = await dns.verifiedHostnames(forAddress: "192.0.2.9", processInstanceID: nil, userID: 501, assertedName: "www.example")
        #expect(names == ["www.example"], "the rule is written for the name the program used, not for the alias")
    }

    /// After a crash the filter tells the new service about the last lookups.
    @Test("an answer told again counts from when it was given, and also when the program that asked has ended")
    func anAnswerToldAgain() async throws {
        let signing = FakeCodeSigning()
        let observer = AuditTokenFixtures.synthetic(pid: 4_321, pidVersion: 7)
        signing.register(.developer(identifier: "org.example.browser", team: "TEAM123456"), auditToken: observer)
        let clock = ManualClock()
        let dns = DNSAttributionService(cache: try DNSHostnameCache(), identity: ProcessIdentityResolver(inspector: signing, clock: clock), clock: clock)
        func told(_ host: String, by token: Data, ago: TimeInterval) -> DNSObservationEnvelope {
            var told = envelope(token, host: host)
            told.secondsAgo = ago
            return told
        }
        func names(_ asserted: String? = nil) async -> [String]? {
            await dns.verifiedHostnames(
                forAddress: "192.0.2.9", processInstanceID: "audit-token:" + observer.base64EncodedString(), userID: 0, assertedName: asserted)
        }
        for bad in [-1, .infinity, .nan, DNSObservationEnvelope.maximumAge + 1] {
            await #expect(throws: DNSAttributionError.invalidEnvelope) { try await dns.record(told("a.example", by: observer, ago: bad)) }
        }
        _ = try await dns.record(told("ended.example", by: AuditTokenFixtures.synthetic(pid: 99), ago: 100))
        #expect(await names() == nil, "what another program looked up says nothing by itself")
        #expect(await names("ended.example") == ["ended.example"])
        _ = try await dns.record(told("a.example", by: observer, ago: 61))
        #expect(await names() == nil, "its lifetime of a minute is over")
        _ = try await dns.record(told("a.example", by: observer, ago: 59))
        #expect(await names() == ["a.example"])
        clock.advance(by: NameConfirmations.lifetime - 101)
        #expect(await names("ended.example") == ["ended.example"])
        clock.advance(by: 1)
        #expect(await names("ended.example") == nil, "a day after the lookup, not after it was told")
    }

    @Test("an answer told again does not take the name from the newer answer of the same program")
    func anAnswerToldAgainAfterANewerOne() async throws {
        let signing = FakeCodeSigning()
        let observer = AuditTokenFixtures.synthetic(pid: 4_321, pidVersion: 7)
        signing.register(.developer(identifier: "org.example.browser", team: "TEAM123456"), auditToken: observer)
        let clock = ManualClock()
        let dns = DNSAttributionService(cache: try DNSHostnameCache(), identity: ProcessIdentityResolver(inspector: signing, clock: clock), clock: clock)
        _ = try await dns.record(envelope(observer))
        var older = envelope(observer, answers: [DNSPacketFixture.a("app.example", [192, 0, 2, 10])])
        older.secondsAgo = 30
        _ = try await dns.record(older)
        let names = await dns.verifiedHostnames(
            forAddress: "192.0.2.9", processInstanceID: "audit-token:" + observer.base64EncodedString(), userID: 0)
        #expect(names == ["app.example"])
    }
}
