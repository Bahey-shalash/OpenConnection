@testable import OpenConnectionKit
import Foundation
import Testing

/// The DNS settings: exceptions with a scope, the limit, profile modes and the problems the proxy would report.
struct DNSSettingsTests {
    @Test("exceptions have a scope and are unique per scope")
    func exceptionsHaveAScopeAndAreUniquePerScope() throws {
        var dns = DNSSettings()
        try dns.addException(domain: "Corp.Example.com.", plainServer: "192.0.2.53")
        try dns.addException(domain: "corp.example.com", plainServer: "", profileID: "work")
        #expect(dns.exceptions.map(\.domain) == ["corp.example.com", "corp.example.com"])
        #expect(dns.exceptions[1].profileID == "work")
        #expect(throws: DNSSettings.ExceptionError.duplicate) { try dns.addException(domain: "CORP.example.com", profileID: "work") }
        #expect(throws: Never.self, "single-label private names are allowed, as the proxy allows them") { try dns.addException(domain: "lan") }
        #expect(throws: Never.self) { try dns.addException(domain: "_srv.local") }
        #expect(throws: DNSSettings.ExceptionError.invalidServer) { try dns.addException(domain: "x.com", plainServer: "dns.example.net") }
        #expect(throws: DNSSettings.ExceptionError.invalidProfile) { try dns.addException(domain: "y.com", profileID: "bad\u{7}id") }
        #expect(throws: Never.self) { try dns.addException(domain: "v6.example.com", plainServer: "2001:db8::53") }
    }

    @Test(
        "a malformed domain is refused as invalid",
        arguments: ["bad domain!", "-x.com", "a..b", "", String(repeating: "a", count: 64) + ".com", "bücher.de", "ｅxample.com", "example\u{3002}com"])
    func malformedDomainIsRefusedAsInvalid(bad: String) {
        var dns = DNSSettings()
        #expect(throws: DNSSettings.ExceptionError.invalidDomain) { try dns.addException(domain: bad) }
    }

    @Test("the limit of exceptions is enforced")
    func limitIsEnforced() throws {
        var dns = DNSSettings()
        for i in 0..<DNSSettings.maximumExceptions { try dns.addException(domain: "h\(i).example.com") }
        #expect(throws: DNSSettings.ExceptionError.tooMany) { try dns.addException(domain: "one-more.example.com") }
    }

    @Test("the profile modes exclude each other and drive the encryption state")
    func profileModesExcludeEachOtherAndDriveEncryptionState() {
        var dns = DNSSettings()
        dns.enabled = true
        #expect(dns.mode(forProfile: "p") == .base)
        dns.setMode(.encryptionOff, forProfile: "p")
        #expect(dns.mode(forProfile: "p") == .encryptionOff)
        #expect(!dns.isEncrypting(activeProfileID: "p"))
        #expect(dns.isEncrypting(activeProfileID: "other"))
        dns.setMode(.ownResolver, forProfile: "p")
        #expect(dns.mode(forProfile: "p") == .ownResolver)
        #expect(dns.disabledInProfiles.isEmpty)
        #expect(dns.isEncrypting(activeProfileID: "p"))
        dns.profileResolvers["p"]?.primary = DNSResolverChoice(dnsProtocol: .udp, host: "192.0.2.1")
        #expect(!dns.isEncrypting(activeProfileID: "p"), "an unencrypted own resolver is not encryption")
        dns.setMode(.base, forProfile: "p")
        #expect(dns.profileResolvers.isEmpty && dns.disabledInProfiles.isEmpty)
    }

    @Test("the problems follow the proxy's rules")
    func problemsUseTheProxysRules() throws {
        var dns = DNSSettings()
        dns.enabled = true
        #expect(dns.problems().isEmpty)
        dns.exceptions = [
            DNSException(domain: "ok.example.com"), DNSException(domain: "ok.example.com"), DNSException(domain: "bad domain"),
            DNSException(domain: "x.com", plainServer: "nope"), DNSException(domain: "y.com", profileID: "gone")
        ]
        let p = dns.problems(profileNames: ["work": "Work"])
        #expect(p.count == 4)
        #expect(p.contains { $0.contains("listed twice") })
        #expect(p.contains { $0.contains("no longer exists") })
        dns.exceptions = []
        dns.disabledInProfiles = ["a"]
        dns.profileResolvers = ["a": DNSProfileResolver(primary: DNSResolverChoice(preset: "Quad9", dnsProtocol: .https))]
        #expect(dns.problems().contains { $0.contains("cannot both") })
        dns.disabledInProfiles = []
        dns.profileResolvers = ["a": DNSProfileResolver(primary: DNSResolverChoice(dnsProtocol: .tls, host: ""))]
        #expect(dns.problems().contains { $0.contains("DNS server of profile a") })
        dns.disabledInProfiles = ["a"]
        dns.profileResolvers["a"]?.secondary = DNSResolverChoice(dnsProtocol: .tls, host: "")
        let named = dns.problems(profileNames: ["a": "Travel"])
        #expect(named.count >= 3)
        #expect(named.allSatisfy { $0.contains("Profile Travel cannot both") || $0.contains("DNS server of profile Travel: ") }, "\(named)")
    }

    @Test("old settings files still decode")
    func oldSettingsFilesStillDecode() throws {
        let old = Data(
            """
            {"enabled": true, "primary": {"preset": "Quad9", "dnsProtocol": "https", "host": "", "spkiBase64": "", "url": ""}, \
            "exceptions": [{"id": "1", "domain": "a.example.com", "plainServer": ""}], \
            "disabledInProfiles": ["p"], "testDomainIsCustom": false, "testDomain": ""}
            """.utf8)
        let dns = try JSONDecoder().decode(DNSSettings.self, from: old)
        #expect(dns.enabled)
        #expect(dns.exceptions[0].profileID == nil)
        #expect(dns.disabledInProfiles == ["p"])
        #expect(dns.profileResolvers.isEmpty)
    }
}
