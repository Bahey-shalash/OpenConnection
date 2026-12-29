import DNSResolver
import Foundation
import PortsTestSupport
import Testing

@testable import DNSProxyCore

/// `DNSRoutedUpstream`: the router sends each query to the upstream of its route and follows the active profile and the system resolvers.
struct DNSRoutedUpstreamTests {
    /// Records which resolvers each query was sent to and answers with an address derived from the primary.
    final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [(name: String, primary: ResolverEndpoint, secondary: ResolverEndpoint?)] = []
        var factoryCalls = 0
        func add(_ name: String, _ primary: ResolverEndpoint, _ secondary: ResolverEndpoint?) {
            lock.lock()
            items.append((name, primary, secondary))
            lock.unlock()
        }
        var entries: [(name: String, primary: ResolverEndpoint, secondary: ResolverEndpoint?)] {
            lock.lock()
            defer { lock.unlock() }
            return items
        }
        func count() {
            lock.lock()
            factoryCalls += 1
            lock.unlock()
        }
    }
    struct EchoUpstream: DNSUpstream {
        let primary: ResolverEndpoint, secondary: ResolverEndpoint?, log: Log
        func resolve(_ query: Data) async throws -> DNSUpstreamAnswer {
            log.add(DNSNameFixture.firstQuestionName(query), primary, secondary)
            return DNSUpstreamAnswer(response: DNS.response(to: query, answers: [DNS.a(DNSNameFixture.firstQuestionName(query), 7)]), endpoint: primary)
        }
    }
    private func make(_ table: DNSRoutingTable, profile: String? = nil, system: DNSRoutedUpstream.SystemResolvers? = (systemA, systemB)) -> (
        DNSRoutedUpstream, DNSQueryHandler, Log
    ) {
        let log = Log()
        let router = DNSRoutedUpstream(table: table, activeProfile: profile, systemResolvers: system) { primary, secondary in
            log.count()
            return EchoUpstream(primary: primary, secondary: secondary, log: log)
        }
        return (router, DNSQueryHandler(upstream: router), log)
    }
    private func ask(_ handler: DNSQueryHandler, _ host: String) async -> Data? { await handler.handle(DNS.query(host), channel: .stream, appAuditToken: nil) }
    private let base = DNSRouteTarget.encrypted(primary: encryptedPrimary, secondary: encryptedSecondary)

    @Test("queries are routed per name and answered normally")
    func queriesAreRoutedPerNameAndAnsweredNormally() async throws {
        let (router, handler, log) = make(DNSRoutingTable(base: base, exceptions: [rule("corp.example"), rule("lab.example", server: "192.0.2.53")]))
        for host in ["www.example.com", "Intranet.CORP.example", "box.lab.example"] {
            let answer = await ask(handler, host)
            #expect(DNS.rcode(try #require(answer)) == 0, "\(host)")
        }
        let entries = log.entries
        #expect(entries.map(\.primary) == [encryptedPrimary, systemA, endpoint(.udp, "192.0.2.53")])
        #expect(entries[0].secondary == encryptedSecondary, "the base route keeps its secondary")
        #expect(entries[1].secondary == systemB, "system route uses the OS's second server as secondary")
        #expect(entries[2].secondary == nil, "an exception's server is used alone")
        #expect(router.statistics == DNSRoutingStatisticsSnapshot(base: 1, profile: 0, exception: 2, systemUnavailable: 0))
    }

    @Test("a profile switch changes the route of later queries only")
    func profileSwitchChangesTheRouteOfLaterQueriesOnly() async throws {
        let table = DNSRoutingTable(base: base, profiles: ["travel": .encryptionOff, "work": .resolver(primary: workPrimary, secondary: nil)])
        let (router, handler, log) = make(table)
        _ = await ask(handler, "one.example")
        router.setActiveProfile("travel")
        _ = await ask(handler, "two.example")
        router.setActiveProfile("work")
        _ = await ask(handler, "three.example")
        router.setActiveProfile("unknown")
        _ = await ask(handler, "four.example")
        router.setActiveProfile(nil)
        _ = await ask(handler, "five.example")
        #expect(log.entries.map(\.primary) == [encryptedPrimary, systemA, workPrimary, encryptedPrimary, encryptedPrimary])
        #expect(router.statistics.profile == 2)
        #expect(router.statistics.base == 3)
    }

    @Test("the starting active profile comes from the settings snapshot")
    func startingActiveProfileComesFromTheSettingsSnapshot() async throws {
        let (_, handler, log) = make(DNSRoutingTable(base: base, profiles: ["travel": .encryptionOff]), profile: "travel")
        _ = await ask(handler, "www.example")
        #expect(log.entries.map(\.primary) == [systemA])
    }

    @Test("no system resolver means SERVFAIL, never the encrypted resolver")
    func noSystemResolverMeansServfailNeverTheEncryptedResolver() async throws {
        let (router, handler, log) = make(DNSRoutingTable(base: base, exceptions: [rule("corp.example")]), system: nil)
        let failed = await ask(handler, "intranet.corp.example")
        #expect(DNS.rcode(try #require(failed)) == 2, "SERVFAIL")
        #expect(log.entries.isEmpty, "a private name must not be sent to the public resolver")
        #expect(router.statistics.systemUnavailable == 1)
        // Ordinary names still resolve, and the system route recovers when the OS reports resolvers again.
        let ordinary = await ask(handler, "www.example.com")
        #expect(DNS.rcode(try #require(ordinary)) == 0)
        router.setSystemResolvers((systemA, nil))
        let recovered = await ask(handler, "intranet.corp.example")
        #expect(DNS.rcode(try #require(recovered)) == 0)
        #expect(log.entries.map(\.primary) == [encryptedPrimary, systemA])
    }

    @Test("system resolver changes are followed")
    func systemResolverChangesAreFollowed() async throws {
        let (router, handler, log) = make(DNSRoutingTable(base: base, exceptions: [rule("corp.example")]))
        _ = await ask(handler, "a.corp.example")
        router.setSystemResolvers((systemB, nil))
        _ = await ask(handler, "b.corp.example")
        #expect(log.entries.map(\.primary) == [systemA, systemB])
    }

    @Test("names of a VPN's network go to its resolver, before the profile and the base, and stop when it goes")
    func namesOfAVPNGoToItsResolver() async throws {
        let table = DNSRoutingTable(
            base: base, exceptions: [rule("named.corp.example", server: "192.0.2.53"), rule("plain.corp.example")], profiles: ["travel": .encryptionOff])
        let (router, handler, log) = make(table)
        let vpn = endpoint(.udp, "10.8.0.1")
        let lab = endpoint(.udp, "10.9.0.1")
        let scoped = try [("corp.example", vpn), ("lab.corp.example", lab)].map {
            DNSScopedResolvers(domain: try #require(DNSDomain($0.0)), resolvers: ($0.1, nil))
        }
        router.setSystemResolvers((systemA, nil), scoped: scoped)
        let hosts = ["www.CORP.example", "a.lab.corp.example", "x.named.corp.example", "plain.corp.example", "notcorp.example"]
        for host in hosts { _ = await ask(handler, host) }
        #expect(log.entries.map(\.primary) == [vpn, lab, endpoint(.udp, "192.0.2.53"), vpn, encryptedPrimary])
        router.setActiveProfile("travel")
        for host in ["www.corp.example", "www.example.com"] { _ = await ask(handler, host) }
        #expect(log.entries.suffix(2).map(\.primary) == [vpn, systemA])
        router.setActiveProfile(nil)
        router.setSystemResolvers((systemA, nil))
        _ = await ask(handler, "www.corp.example")
        #expect(log.entries.last?.primary == encryptedPrimary, "without the VPN the name is like any other")
    }

    @Test("upstreams are built once per route")
    func upstreamsAreBuiltOncePerRoute() async throws {
        let (_, handler, log) = make(DNSRoutingTable(base: base, exceptions: [rule("corp.example")]))
        for _ in 0..<5 {
            _ = await ask(handler, "a.example")
            _ = await ask(handler, "b.corp.example")
        }
        #expect(log.factoryCalls == 2)
    }

    @Test("an empty table and a system base work")
    func emptyTableAndSystemBaseWork() async throws {
        let (_, handler, log) = make(DNSRoutingTable(base: .system))
        _ = await ask(handler, "www.example.com")
        #expect(log.entries.map(\.primary) == [systemA])
    }

    @Test("concurrent queries during profile flips all get an answer")
    func concurrentQueriesDuringProfileFlipsAllGetAnAnswer() async throws {
        let (router, handler, _) = make(DNSRoutingTable(base: base, profiles: ["travel": .encryptionOff]))
        await withTaskGroup(of: UInt16?.self) { group in
            for index in 0..<60 {
                group.addTask {
                    if index % 7 == 0 { router.setActiveProfile(index % 2 == 0 ? "travel" : nil) }
                    return (await handler.handle(DNS.query("h\(index).example"), channel: .stream, appAuditToken: nil)).map(DNS.rcode)
                }
            }
            for await rcode in group { #expect(rcode == 0) }
        }
    }

    /// A system-only proxy without known system resolvers hands flows back to the OS (seen in the test VM at start).
    @Test("a system-only router without resolvers cannot answer until they are known")
    func systemOnlyRouterWithoutResolversCannotAnswerUntilTheyAreKnown() throws {
        let router = DNSRoutedUpstream(table: DNSRoutingTable(base: .system), activeProfile: nil, systemResolvers: nil) { _, _ in
            throw DNSRoutingError.noSystemResolver
        }
        #expect(router.cannotAnswerAnything)
        router.setSystemResolvers((primary: try ResolverEndpoint(kind: .udp, host: "10.211.55.1"), secondary: nil))
        #expect(!router.cannotAnswerAnything)
        #expect(throws: Never.self, "a scoped link-local resolver, as Parallels hands out") {
            try ResolverEndpoint(kind: .udp, host: "fe80::21c:42ff:fe00:18%en0")
        }
    }
}
