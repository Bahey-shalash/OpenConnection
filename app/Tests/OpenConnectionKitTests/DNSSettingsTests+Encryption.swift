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
}
