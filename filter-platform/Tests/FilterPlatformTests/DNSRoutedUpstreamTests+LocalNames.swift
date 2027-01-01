import DNSResolver
import Foundation
import Testing

@testable import DNSProxyCore

/// Names that only the network itself knows, while lookups are encrypted (`DNSLocalNames`).
extension DNSRoutedUpstreamTests {
    private var router: ResolverEndpoint { endpoint(.udp, "192.168.1.1") }
    private static let localNames = [
        "nas.home.arpa", "Wiki.INTERNAL", "ipv4only.arpa", "5.1.168.192.in-addr.arpa", "lb._dns-sd._udp.0.1.168.192.in-addr.arpa",
        "1.0.0.10.in-addr.arpa", "9.9.31.172.in-addr.arpa", "1.0.254.169.in-addr.arpa", "1.0.0.0.d.f.ip6.arpa", "1.0.0.0.8.e.f.ip6.arpa",
        "nas.lan", "Printer.Home", "wiki.corp", "wiki.intranet", "nas.private", "server.localdomain", "fritz.box", "nas.fritz.box", "speedport.ip"
    ]

    @Test("a name only the network knows goes to its own server", arguments: localNames)
    func localNamesGoToTheNetwork(name: String) async throws {
        let (_, handler, log) = make(DNSRoutingTable(base: base), system: (router, nil))
        #expect(DNS.rcode(try #require(await ask(handler, name))) == 0)
        #expect(log.entries.map(\.primary) == [router])
    }

    @Test(
        "an ordinary name stays encrypted",
        arguments: [
            "example.com", "home.arpa.example", "internal.example", "myinternal.example", "x.ipv4only.arpa", "8.8.8.8.in-addr.arpa", "1.1.32.172.in-addr.arpa",
            "1.1.15.172.in-addr.arpa", "1.0.0.2.ip6.arpa", "lan.example", "atlan", "myfritz.box", "other.box", "example.ip", "nas", "headache", "home", "corp",
            "private", "internal"
        ])
    func ordinaryNamesStayEncrypted(name: String) async throws {
        let (_, handler, log) = make(DNSRoutingTable(base: base), system: (router, nil))
        _ = await ask(handler, name)
        #expect(log.entries.map(\.primary) == [encryptedPrimary])
    }

    /// Sent there they would be readable all the way, and a public server cannot answer them.
    @Test("with a public server from the network local names stay encrypted, except the one about IPv4 addresses")
    func localNamesDoNotGoToAPublicServerReadable() async throws {
        let (upstream, handler, log) = make(DNSRoutingTable(base: base), system: (systemA, systemB))
        for name in ["nas.home.arpa", "nas.lan", "fritz.box", "ipv4only.arpa"] { _ = await ask(handler, name) }
        #expect(log.entries.map(\.primary) == [encryptedPrimary, encryptedPrimary, encryptedPrimary, systemA])
        upstream.setSystemResolvers((systemA, router))
        _ = await ask(handler, "nas.home.arpa")
        #expect(log.entries.last?.primary == router)
        #expect(log.entries.last?.secondary == nil, "only the private one of the two")
    }

    @Test("without a server from the network local names go where the others go")
    func localNamesWithoutANetworkServer() async throws {
        let (_, handler, log) = make(DNSRoutingTable(base: base), system: nil)
        #expect(DNS.rcode(try #require(await ask(handler, "nas.home.arpa"))) == 0)
        #expect(log.entries.map(\.primary) == [encryptedPrimary])
    }

    @Test("the user's exception and their own server on the network come first")
    func theUsersChoiceComesFirst() async throws {
        let named = endpoint(.udp, "192.0.2.53")
        let (_, handler, log) = make(DNSRoutingTable(base: base, exceptions: [rule("internal", server: "192.0.2.53")]), system: (router, nil))
        _ = await ask(handler, "wiki.internal")
        #expect(log.entries.map(\.primary) == [named])
        let own = try ResolverEndpoint(kind: .tls, host: "192.168.1.2", serverName: "dns.home.example")
        let (_, second, secondLog) = make(DNSRoutingTable(base: .encrypted(primary: own, secondary: nil)), system: (router, nil))
        _ = await ask(second, "nas.home.arpa")
        #expect(secondLog.entries.map(\.primary) == [own])
    }

    /// Companies with an Active Directory named `.local`: macOS asks for the SOA of `local`, and only when the network has one does it ask a
    /// DNS server for such names at all. A public server has none, so nothing of the company was found.
    @Test("the check for a network that serves .local, and its names, go to the network")
    func dotLocalNamesOfACompanyGoToTheNetwork() async throws {
        let (upstream, handler, log) = make(DNSRoutingTable(base: base), system: (router, nil))
        _ = await handler.handle(DNS.query("local", type: 6), channel: .stream, appAuditToken: nil)
        for name in ["dc1.Company.local", "company.local"] { _ = await ask(handler, name) }
        #expect(log.entries.map(\.primary) == [router, router, router])
        // Typed in an address bar it is a word like any other, and `local` elsewhere in a name says nothing.
        for name in ["local", "local.example", "notlocal"] { _ = await ask(handler, name) }
        _ = await handler.handle(DNS.query("home", type: 6), channel: .stream, appAuditToken: nil)
        #expect(log.entries.dropFirst(3).map(\.primary) == Array(repeating: encryptedPrimary, count: 4))
        upstream.setSystemResolvers((systemA, nil))
        _ = await handler.handle(DNS.query("local", type: 6), channel: .stream, appAuditToken: nil)
        #expect(log.entries.last?.primary == encryptedPrimary, "a public server does not get it readable")
    }
}
