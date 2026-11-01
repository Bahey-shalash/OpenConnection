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
}
