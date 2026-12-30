import Testing

@testable import OpenConnectionKit

/// What the exceptions accept and when the settings say lookups are encrypted.
extension DNSSettingsTests {
    @Test("an exception is refused when malformed or repeated, and encryption follows the settings")
    func exceptionIsRefusedWhenMalformedOrRepeatedAndEncryptionFollowsTheSettings() throws {
        var dns = DNSSettings()
        #expect(throws: (any Error).self) { try dns.addException(domain: "bad domain!") }
        #expect(throws: (any Error).self) { try dns.addException(domain: "a.example.com", plainServer: "nope") }
        try dns.addException(domain: "a.example.com")
        #expect(throws: (any Error).self) { try dns.addException(domain: "A.example.com") }
        #expect(!dns.isEncrypting(activeProfileID: nil))
        dns.enabled = true
        #expect(dns.isEncrypting(activeProfileID: nil))
        dns.disabledInProfiles = ["travel"]
        #expect(!dns.isEncrypting(activeProfileID: "travel"))
        #expect(dns.isEncrypting(activeProfileID: "home"))
        dns.primary = DNSResolverChoice()
        #expect(!dns.isEncrypting(activeProfileID: nil), "an incomplete resolver never claims encryption")
    }

    /// Such a server once counted as encrypted, and the proxy asked it: every name was readable on the network with "Encrypt lookups" on.
    @Test(
        "a server without encryption is a problem as first, backup and profile server while lookups are to be encrypted",
        arguments: [DNSProtocolChoice.udp, .tcp])
    func aPlainServerIsAProblem(proto: DNSProtocolChoice) {
        let plain = DNSResolverChoice(dnsProtocol: proto, host: "192.0.2.1")
        #expect(plain.validate().isEmpty, "nothing else is wrong with it")
        var dns = DNSSettings()
        dns.primary = plain
        dns.secondary = plain
        dns.profileResolvers["work"] = DNSProfileResolver(primary: plain, secondary: plain)
        #expect(dns.problems().isEmpty, "nothing is encrypted, so it is as good as any")
        dns.enabled = true
        #expect(dns.problems().count == 4)
        #expect(dns.problems().allSatisfy { $0.hasSuffix("This protocol does not encrypt lookups. Choose HTTPS, TLS or QUIC.") })
        #expect(!dns.isEncrypting(activeProfileID: nil))
        #expect(!dns.isEncrypting(activeProfileID: "work"))
    }
}
