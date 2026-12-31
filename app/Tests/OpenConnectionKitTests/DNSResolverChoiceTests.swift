@testable import OpenConnectionKit
import Foundation
import Testing

struct DNSResolverChoiceTests {
    @Test("a bootstrap address is for DoH and DoT server names only")
    func bootstrapAddressIsForDoHAndDoTNamesOnly() {
        var doh = DNSResolverChoice(dnsProtocol: .https, host: "dns.example.net", url: "https://dns.example.net/dns-query", bootstrapAddress: "192.0.2.7")
        #expect(doh.validate().isEmpty, "DoH takes a bootstrap address")
        #expect(doh.effectiveBootstrap == "192.0.2.7")
        #expect(doh.serverName == "dns.example.net")
        doh.bootstrapAddress = "not an ip"
        #expect(!doh.validate().isEmpty)
        let dot = DNSResolverChoice(dnsProtocol: .tls, host: "dns.example.net", bootstrapAddress: "2001:db8::7")
        #expect(dot.validate().isEmpty)
        #expect(
            !DNSResolverChoice(dnsProtocol: .tls, host: "192.0.2.9", bootstrapAddress: "192.0.2.7").validate().isEmpty, "a bootstrap address is for names only")
        #expect(DNSResolverChoice(preset: "Quad9", dnsProtocol: .https).effectiveBootstrap == "9.9.9.9")
    }

    @MainActor @Test("a public server takes nothing along that was typed for one's own, and going back brings it again")
    func publicServerTakesNothingOfOnesOwn() {
        let store = SettingsStore(AppSettings())
        let own = DNSResolverChoice(
            dnsProtocol: .tls, host: "dns.home.example", port: 8853, spkiBase64: Data(repeating: 1, count: 32).base64EncodedString(),
            bootstrapAddress: "192.168.1.2")
        var choice = own
        store.choose(server: "Cloudflare", for: &choice, at: "/1")
        #expect(choice.preset == "Cloudflare")
        #expect(choice.port == nil)
        #expect(choice.spkiBase64.isEmpty, "the pin of another server would refuse every answer")
        #expect(choice.effectiveBootstrap == "1.1.1.1")
        store.choose(server: "Quad9", for: &choice, at: "/1")
        store.choose(server: nil, for: &choice, at: "/1")
        #expect(choice == own)
    }

    /// The field took a port for DoH and lookups still went to the one in the URL.
    @Test("a profile's own DNS server comes back when the profile is set to use it again")
    @MainActor func aProfilesOwnServerSurvivesAnotherChoice() {
        let store = SettingsStore(AppSettings())
        store.setDNSMode(.ownResolver, forProfile: "work")
        let typed = DNSProfileResolver(primary: DNSResolverChoice(host: "dns.work.example", url: "https://dns.work.example/dns-query"))
        store.settings.dns.profileResolvers["work"] = typed
        for other in [DNSProfileMode.base, .encryptionOff] {
            store.setDNSMode(other, forProfile: "work")
            store.setDNSMode(.ownResolver, forProfile: "work")
            #expect(store.settings.dns.profileResolvers["work"] == typed)
        }
        #expect(store.settings.dns.disabledInProfiles.isEmpty)
    }

    @Test("DoH takes its port from the URL, so it has no port field and no problem with one left over")
    func dohHasNoPortOfItsOwn() {
        var choice = DNSResolverChoice(dnsProtocol: .https, host: "dns.example.net", port: 0, url: "https://dns.example.net:8443/dns-query")
        #expect(!choice.hasPortField)
        #expect(choice.validate().isEmpty, "nothing on the page could correct it")
        choice.dnsProtocol = .tls
        #expect(choice.hasPortField)
        #expect(!choice.validate().isEmpty)
    }

    /// They were taken without a word, and the DNS proxy then kept its old settings.
    @Test(
        "a server name the DNS proxy would refuse is said to be wrong",
        arguments: ["dns.example.net:853", "my_server.example", "[2001:db8::1]", "dns..example", "-dns.example", "dns.exämple.net"])
    func serverNameTheProxyRefuses(host: String) {
        #expect(!DNSResolverChoice(dnsProtocol: .tls, host: host).validate().isEmpty)
    }

    @Test(
        "a server name or address the DNS proxy takes is taken",
        arguments: ["dns.example.net", "dns.example.net.", "DNS.Example.NET", "192.0.2.1", "2001:db8::1", "fe80::1%en0", "resolver"])
    func serverNameTheProxyTakes(host: String) {
        #expect(DNSResolverChoice(dnsProtocol: .tls, host: host).validate().isEmpty)
    }

    @Test(
        "a DoH address the DNS proxy would refuse is said to be wrong",
        arguments: ["https://dns.example:70000/q", "https://dns.example:0/q", "https://dns_1.example/q"])
    func dohAddressTheProxyRefuses(url: String) {
        #expect(!DNSResolverChoice(dnsProtocol: .https, host: "dns.example", url: url).validate().isEmpty)
    }

    /// The extra address replaces the lookup of the name in the URL, so what counts is that name and not the host field.
    @Test("an extra IP address goes with a DoH address that names its server")
    func extraAddressGoesByTheDoHAddress() {
        let numeric = DNSResolverChoice(dnsProtocol: .https, host: "dns.example", url: "https://192.0.2.1/q", bootstrapAddress: "192.0.2.7")
        #expect(!numeric.validate().isEmpty)
        let named = DNSResolverChoice(dnsProtocol: .https, host: "192.0.2.1", url: "https://dns.example/q", bootstrapAddress: "192.0.2.7")
        #expect(named.validate().isEmpty)
    }
}
