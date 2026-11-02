import Foundation
import Testing

@testable import OpenConnectionKit

/// When a resolver choice is complete: its preset, protocol, host, certificate pin and address fit together.
extension DNSResolverChoiceTests {
    @Test("a resolver choice is valid when its preset, protocol, host, pin and address fit together")
    func resolverChoiceIsValidWhenItsPresetProtocolHostPinAndAddressFitTogether() {
        #expect(DNSResolverChoice(preset: "Quad9", dnsProtocol: .https).validate().isEmpty)
        #expect(!DNSResolverChoice(preset: "Google", dnsProtocol: .quic).validate().isEmpty)
        #expect(!DNSResolverChoice(dnsProtocol: .tls, host: "").validate().isEmpty)
        #expect(
            DNSResolverChoice(dnsProtocol: .tls, host: "dns.example.net", port: 853, spkiBase64: Data(repeating: 1, count: 32).base64EncodedString()).validate()
                .isEmpty)
        #expect(!DNSResolverChoice(dnsProtocol: .tls, host: "dns.example.net", spkiBase64: "not base64!!").validate().isEmpty)
        #expect(
            !DNSResolverChoice(dnsProtocol: .tls, host: "dns.example.net", spkiBase64: Data(repeating: 1, count: 16).base64EncodedString()).validate().isEmpty)
        #expect(!DNSResolverChoice(dnsProtocol: .https, host: "dns.example.net", url: "http://dns.example.net/q").validate().isEmpty)
        #expect(DNSResolverChoice(dnsProtocol: .https, host: "dns.example.net", url: "https://dns.example.net/dns-query").validate().isEmpty)
        #expect(
            !DNSResolverChoice(dnsProtocol: .udp, host: "192.0.2.1", spkiBase64: Data(repeating: 1, count: 32).base64EncodedString()).validate().isEmpty)
        #expect(!DNSResolverChoice(dnsProtocol: .tcp, host: "bad host").validate().isEmpty)
    }

    @Test("the default secondary resolver is Cloudflare over TLS")
    func defaultSecondaryResolverIsCloudflareOverTLS() {
        #expect(DNSResolverChoice.secondaryDefault.preset == "Cloudflare")
        #expect(DNSResolverChoice.secondaryDefault.dnsProtocol == .tls)
    }
}
