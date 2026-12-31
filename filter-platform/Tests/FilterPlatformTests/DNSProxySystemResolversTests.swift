import DNSResolver
import Foundation
import NetworkExtension
import SharedTestSupport
import Testing

@testable import DNSProxyCore
@testable import FilterPlatform

/// `DNSProxySystemResolvers`: the system resolvers come from the NetworkExtension DNS settings, then from the global configuration (N19).
struct DNSProxySystemResolversTests {
    private let scratch = ScratchFolder("resolver-files")

    @Test("the system resolver mapping uses only advertised servers and names")
    func systemResolverMappingUsesOnlyAdvertisedServersAndNames() throws {
        let cleartext = NEDNSSettings(servers: ["192.0.2.1", "192.0.2.2", "192.0.2.1"])
        let mapped = try DNSProxySystemResolvers.endpoints(from: [cleartext])
        #expect(try mapped.primary == ResolverEndpoint(kind: .udp, host: "192.0.2.1"))
        #expect(try mapped.secondary == ResolverEndpoint(kind: .udp, host: "192.0.2.2"))
        let tls = NEDNSOverTLSSettings(servers: ["2001:db8::53"])
        tls.serverName = "dot.example"
        let https = NEDNSOverHTTPSSettings(servers: ["192.0.2.9"])
        https.serverURL = URL(string: "https://doh.example/dns-query")
        let encrypted = try DNSProxySystemResolvers.endpoints(from: [tls, https])
        #expect(try encrypted.primary == ResolverEndpoint(kind: .tls, host: "2001:db8::53", serverName: "dot.example"))
        #expect(encrypted.secondary?.kind == .https)
        #expect(encrypted.secondary?.host == "doh.example")
        #expect(throws: DNSProxyError.noUsableSystemResolver) { try DNSProxySystemResolvers.endpoints(from: nil) }
        // The global configuration fallback: plain DNS, first two distinct usable servers, scoped link-local accepted.
        let global = try DNSProxySystemResolvers.endpoints(fromServers: ["fe80::21c:42ff:fe00:18%en0", "not an address", "10.211.55.1", "10.211.55.1"])
        #expect(global.primary.host == "10.211.55.1")
        #expect(global.secondary?.host == "fe80::21c:42ff:fe00:18%en0", "routable addresses come first")
        #expect(global.primary.kind == .udp)
        #expect(throws: (any Error).self) { try DNSProxySystemResolvers.endpoints(fromServers: []) }
        #expect(throws: (any Error).self) { try DNSProxySystemResolvers.endpoints(from: [NEDNSSettings(servers: ["not an address!"])]) }
    }

    /// Foundation takes any number for the port of an address, and a configuration profile can hold one: converting it stopped the proxy.
    @Test("an encrypted resolver with an impossible port is left out", arguments: [70_000, 0])
    func anEncryptedResolverWithAnImpossiblePortIsLeftOut(port: Int) throws {
        let broken = NEDNSOverHTTPSSettings(servers: ["192.0.2.9"])
        broken.serverURL = try #require(URL(string: "https://doh.example:\(port)/dns-query"))
        let mapped = try DNSProxySystemResolvers.endpoints(from: [broken, NEDNSSettings(servers: ["192.0.2.1"])])
        #expect(try mapped.primary == ResolverEndpoint(kind: .udp, host: "192.0.2.1"))
        #expect(mapped.secondary == nil)
    }

    /// Pins invariants.md N19: the NetworkExtension view wins over the global configuration, and an empty one is not enough.
    /// (The `State:/Network/Global/DNS` read has no seam, so the fallback branch is not exercised.)
    @Test("the NetworkExtension view is used before the global configuration")
    func theNetworkExtensionViewIsUsedBeforeTheGlobalConfiguration() throws {
        let current = try #require(DNSProxySystemResolvers.current([NEDNSSettings(servers: ["192.0.2.1", "192.0.2.2"])]))
        #expect(try current.primary == ResolverEndpoint(kind: .udp, host: "192.0.2.1"))
        #expect(try current.secondary == ResolverEndpoint(kind: .udp, host: "192.0.2.2"))
        #expect(throws: (any Error).self) { try DNSProxySystemResolvers.endpoints(from: [NEDNSSettings(servers: [])]) }
    }

    @Test("a resolver for some names only is kept apart from the general one")
    func aResolverForSomeNamesIsKeptApart() throws {
        let vpn = NEDNSSettings(servers: ["10.8.0.1", "10.8.0.2"])
        vpn.matchDomains = ["corp.example", "bad name"]
        let everything = NEDNSSettings(servers: ["192.0.2.1"])
        everything.matchDomains = [""]
        #expect(try DNSProxySystemResolvers.endpoints(from: [vpn, everything]).primary.host == "192.0.2.1")
        #expect(throws: DNSProxyError.noUsableSystemResolver) { try DNSProxySystemResolvers.endpoints(from: [vpn]) }
        let scoped = DNSProxySystemResolvers.scoped([vpn, everything]).filter { $0.domain == DNSDomain("corp.example") }
        #expect(scoped.first?.resolvers.primary.host == "10.8.0.1" && scoped.first?.resolvers.secondary?.host == "10.8.0.2")
    }

    /// Its server became the one for every name, so a company's server heard of all the sites visited.
    @Test("a resolver for names that cannot be read is not the one for all others", arguments: ["bad name", "*", "*.", "*.*.corp.example"])
    func aResolverForUnreadableNamesIsNotTheGeneralOne(name: String) throws {
        let vpn = NEDNSSettings(servers: ["10.8.0.1"])
        vpn.matchDomains = [name]
        #expect(!DNSProxySystemResolvers.scoped([vpn]).contains { $0.resolvers.primary.host == "10.8.0.1" })
        #expect(try DNSProxySystemResolvers.endpoints(from: [vpn, NEDNSSettings(servers: ["192.0.2.1"])]).primary.host == "192.0.2.1")
        #expect(throws: DNSProxyError.noUsableSystemResolver) { try DNSProxySystemResolvers.endpoints(from: [vpn]) }
    }

    /// Apple documents `*.corp.example` as another way to write `corp.example`. Without its server the company's names went to a public one.
    @Test("a match domain may begin with a wildcard")
    func aMatchDomainMayBeginWithAWildcard() async throws {
        let vpn = NEDNSSettings(servers: ["10.8.0.1"])
        vpn.matchDomains = ["*.corp.example"]
        let other = NEDNSSettings(servers: ["192.0.2.1"])
        let scoped = DNSProxySystemResolvers.scoped([vpn, other]).filter { $0.resolvers.primary.host == "10.8.0.1" }
        #expect(scoped.map(\.domain.description) == ["corp.example"])
        let service: [String: Any] = ["ServerAddresses": ["10.8.0.1"], "SupplementalMatchDomains": ["*.corp.example"]]
        #expect(DNSProxySystemResolvers.scoped(fromServices: ["A": service]).map(\.domain.description) == ["corp.example"])
        let log = DNSRoutedUpstreamTests.Log()
        let router = DNSRoutedUpstream(table: DNSRoutingTable(base: .system), activeProfile: nil, systemResolvers: nil) {
            DNSRoutedUpstreamTests.EchoUpstream(primary: $0, secondary: $1, log: log)
        }
        router.setSystemResolvers(try DNSProxySystemResolvers.endpoints(from: [vpn, other]), scoped: scoped)
        for (name, server) in [
            ("www.corp.example", "10.8.0.1"), ("corp.example", "10.8.0.1"), ("www-corp.example", "192.0.2.1"), ("news.example", "192.0.2.1")
        ] {
            #expect(try await router.resolve(DNS.query(name)).endpoint.host == server, "\(name)")
        }
    }

    /// A configuration profile may give the name of an encrypted server alone. The lookups went to the plain server of the network instead.
    @Test("an encrypted resolver without an address is reached by its name")
    func anEncryptedResolverWithoutAnAddressIsReachedByItsName() throws {
        let https = NEDNSOverHTTPSSettings(servers: [])
        https.serverURL = URL(string: "https://doh.example/dns-query")
        let tls = NEDNSOverTLSSettings(servers: [])
        tls.serverName = "dot.example"
        let mapped = try DNSProxySystemResolvers.endpoints(from: [https, tls])
        #expect(try mapped.primary == ResolverEndpoint(kind: .https, host: "doh.example", url: #require(https.serverURL)))
        #expect(try mapped.secondary == ResolverEndpoint(kind: .tls, host: "dot.example", serverName: "dot.example"))
    }

    /// A VPN or a local resolver may listen on another port than 53. Its names were asked for on the usual one, where nobody answers.
    @Test("a resolver of the network is asked on the port macOS has for it", arguments: [5_354, 0, 70_000])
    func aNetworkResolverIsAskedOnItsPort(port: Int) throws {
        let dns: [String: Any] = ["ServerAddresses": ["127.0.0.1"], "ServerPort": port, "SupplementalMatchDomains": ["corp.example"]]
        let expected = try ResolverEndpoint(kind: .udp, host: "127.0.0.1", port: port == 5_354 ? 5_354 : 53)
        #expect(try DNSProxySystemResolvers.endpoints(fromConfiguration: dns).primary == expected)
        #expect(DNSProxySystemResolvers.scoped(fromServices: ["State:/Network/Service/A/DNS": dns]).map(\.resolvers.primary) == [expected])
    }

    @Test("the services macOS knows give their match domains, never their search domains")
    func servicesGiveTheirMatchDomains() {
        let services: [String: [String: Any]] = [
            "State:/Network/Service/B/DNS": ["ServerAddresses": ["10.8.0.1"], "SupplementalMatchDomains": ["corp.example", "8.10.in-addr.arpa"]],
            "State:/Network/Service/A/DNS": ["ServerAddresses": ["192.0.2.1"], "SearchDomains": ["cafe.example"], "DomainName": "cafe.example"],
            "State:/Network/Service/C/DNS": ["ServerAddresses": ["10.9.0.1"], "SupplementalMatchDomains": [""]],
            "State:/Network/Service/D/DNS": ["SupplementalMatchDomains": ["none.example"]]
        ]
        let found = DNSProxySystemResolvers.scoped(fromServices: services)
        #expect(found.map { "\($0.domain) \($0.resolvers.primary.host)" } == ["corp.example 10.8.0.1", "8.10.in-addr.arpa 10.8.0.1"])
    }

    /// macOS asks these servers for the names in the files (`man 5 resolver`), as tools for developers and some VPN programs set it up. Behind the
    /// proxy the names went to the server for everything, which does not know them.
    @Test(
        "a file in /etc/resolver names the servers for its domain",
        arguments: [
            ("test", "nameserver 127.0.0.1\n", "test 127.0.0.1:53"),
            ("test", "# made by a tool\r\nnameserver 127.0.0.1\r\nport 5353\r\n", "test 127.0.0.1:5353"),
            ("corp.example", "nameserver 10.8.0.1\nnameserver\tfd00::1\nnameserver 10.8.0.3", "corp.example 10.8.0.1:53 fd00::1:53"),
            ("vpn", "domain lab.example.\nnameserver 10.8.0.1.5354\ntimeout 1\nport 99999", "lab.example 10.8.0.1:5354"),
            ("test", "nameserver dns.example\nport 53", nil), ("test", "options mdns\n", nil), ("not a name", "nameserver 10.8.0.1", nil),
            ("test", "domain .\nnameserver 10.8.0.1", nil)
        ])
    func aResolverFileNamesItsServers(file: String, text: String, expected: String?) throws {
        let folder = try scratch.directory()
        try Data(text.utf8).write(to: folder.appendingPathComponent(file))
        let known = DNSProxySystemResolvers.scoped(nil, files: folder.appendingPathComponent("missing")).count
        let found = DNSProxySystemResolvers.scoped(nil, files: folder).dropFirst(known).map { scope in
            ([scope.domain.description] + [scope.resolvers.primary, scope.resolvers.secondary].compactMap(\.self).map { "\($0.host):\($0.port)" })
                .joined(separator: " ")
        }
        #expect(found == [expected].compactMap(\.self))
    }
}
