import DNSResolver
import Foundation
import Testing

@testable import DNSProxyCore

/// The login page of a Wi-Fi, while lookups are encrypted (`WiFiLogin`).
extension DNSRoutedUpstreamTests {
    private func askFromLoginWindow(_ handler: DNSQueryHandler, _ host: String) async -> Data? {
        await handler.handle(DNS.query(host), channel: .datagram, appAuditToken: nil, forLoginWindow: true)
    }

    @Test(
        "macOS's check for a login page goes to the network's server, public or not",
        arguments: ["captive.apple.com", "Captive.Apple.COM", "captive.g.aaplimg.com"])
    func theCheckGoesToTheNetwork(name: String) async throws {
        let (router, handler, log) = make(DNSRoutingTable(base: base))
        #expect(DNS.rcode(try #require(await ask(handler, name))) == 0)
        #expect(log.entries.map(\.primary) == [systemA])
        #expect(log.entries.first?.secondary == systemB)
        #expect(router.statistics.exception == 1)
        for other in ["g.aaplimg.com", "www.captive.apple.com", "captive.apple.com.example"] { _ = await ask(handler, other) }
        #expect(log.entries.dropFirst().map(\.primary) == [encryptedPrimary, encryptedPrimary, encryptedPrimary])
    }

    @Test("every lookup of the login window goes to the network's server, and only those")
    func theLoginWindowAsksTheNetwork() async throws {
        let (router, handler, log) = make(DNSRoutingTable(base: base))
        _ = await askFromLoginWindow(handler, "login.hotel.example")
        _ = await ask(handler, "login.hotel.example")
        #expect(log.entries.map(\.primary) == [systemA, encryptedPrimary])
        #expect(router.statistics == DNSRoutingStatisticsSnapshot(base: 1, profile: 0, exception: 1, systemUnavailable: 0))
    }

    /// The user's own server at home cannot be reached from a hotel.
    @Test("an encrypted server on the user's own network does not keep them")
    func aServerAtHomeDoesNotKeepThem() async throws {
        let own = try ResolverEndpoint(kind: .tls, host: "192.168.1.2", serverName: "dns.home.example")
        let (_, handler, log) = make(DNSRoutingTable(base: .encrypted(primary: own, secondary: nil)))
        _ = await ask(handler, "captive.apple.com")
        _ = await askFromLoginWindow(handler, "login.hotel.example")
        #expect(log.entries.map(\.primary) == [systemA, systemA])
    }

    /// A configuration profile makes the system's resolver an encrypted one, which cannot be reached before the login either.
    @Test("the login page is found when the system's own resolver is encrypted, and nothing else is asked readably", arguments: [true, false])
    func theLoginPageIsFoundWithAnEncryptedSystemResolver(isSystemBase: Bool) async throws {
        let system = endpoint(.tls, "dot.system.example")
        let chosen = isSystemBase ? system : encryptedPrimary
        let (router, handler, log) = make(DNSRoutingTable(base: isSystemBase ? .system : base), system: (system, nil))
        router.setSystemResolvers((system, nil), network: (systemA, systemB))
        _ = await ask(handler, "captive.apple.com")
        _ = await askFromLoginWindow(handler, "login.hotel.example")
        #expect(log.entries.map(\.primary) == [systemA, systemA])
        for name in ["login.hotel.example", "www.example", "fritz.box", "nas.home.arpa", "1.1.168.192.in-addr.arpa"] { _ = await ask(handler, name) }
        #expect(log.entries.dropFirst(2).map(\.primary) == [chosen, chosen, chosen, chosen, chosen])
        router.setSystemResolvers((system, nil))
        _ = await askFromLoginWindow(handler, "login.hotel.example")
        #expect(log.entries.last?.primary == chosen, "the network named no server")
    }
    @Test("with a plain system resolver the login page is asked for like any other name")
    func aPlainSystemResolverIsAskedAsUsual() async throws {
        let (router, handler, log) = make(DNSRoutingTable(base: .system))
        router.setSystemResolvers((systemA, nil), network: (systemB, nil))
        _ = await askFromLoginWindow(handler, "login.hotel.example")
        #expect(log.entries.map(\.primary) == [systemA])
        #expect(router.statistics.base == 1)
    }

    @Test("the user's exceptions and a VPN's names come first, and without a network server the encrypted one is asked")
    func theUsersChoiceComesBeforeTheLoginWindow() async throws {
        let (router, handler, log) = make(DNSRoutingTable(base: base, exceptions: [rule("hotel.example", server: "192.0.2.53")]))
        let vpn = endpoint(.udp, "10.8.0.1")
        router.setSystemResolvers((systemA, nil), scoped: [DNSScopedResolvers(domain: try #require(DNSDomain("corp.example")), resolvers: (vpn, nil))])
        _ = await askFromLoginWindow(handler, "login.hotel.example")
        _ = await askFromLoginWindow(handler, "www.corp.example")
        router.setSystemResolvers(nil)
        _ = await askFromLoginWindow(handler, "page.example")
        #expect(log.entries.map(\.primary) == [endpoint(.udp, "192.0.2.53"), vpn, encryptedPrimary])
    }

    @Test("the login window's flows keep that mark through the engine, over UDP and TCP")
    func theEngineKeepsTheMark() async throws {
        let (_, handler, log) = make(DNSRoutingTable(base: base))
        let engine = DNSProxyEngine(handler: handler)
        let udp = FakeDatagramFlow()
        let tcp = FakeStreamFlow()
        #expect(engine.acceptDatagramFlow(udp, appAuditToken: nil, forLoginWindow: true))
        #expect(engine.acceptStreamFlow(tcp, appAuditToken: nil, forLoginWindow: true))
        udp.push([(DNS.query("login.hotel.example"), 1)])
        tcp.push(try #require(DNSStreamFrameBuffer.encode(DNS.query("login.hotel.example"))))
        await until("both questions") { log.entries.count == 2 }
        #expect(log.entries.map(\.primary) == [systemA, systemA])
        udp.fail()
        tcp.endOfStream()
        await engine.waitForFlows()
    }

    @Test("the login window is known by macOS's own names for it")
    func theLoginWindowIsKnownByItsIdentifier() {
        #expect(WiFiLogin.isLoginWindow("com.apple.CaptiveNetworkAssistant"))
        #expect(WiFiLogin.isLoginWindow("com.apple.captiveagent"))
        #expect(!WiFiLogin.isLoginWindow("com.apple.Safari"))
        #expect(!WiFiLogin.isLoginWindow(""))
    }
}
