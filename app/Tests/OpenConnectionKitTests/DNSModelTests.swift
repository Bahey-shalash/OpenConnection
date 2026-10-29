import XCTest
@testable import OpenConnectionKit

// MARK: DNS model

final class DNSModelTests: XCTestCase {
    func testExceptionsHaveAScopeAndAreUniquePerScope() throws {
        var dns = DNSSettings()
        try dns.addException(domain: "Corp.Example.com.", plainServer: "192.0.2.53")
        try dns.addException(domain: "corp.example.com", plainServer: "", profileID: "work")
        XCTAssertEqual(dns.exceptions.map(\.domain), ["corp.example.com", "corp.example.com"])
        XCTAssertEqual(dns.exceptions[1].profileID, "work")
        XCTAssertThrowsError(try dns.addException(domain: "CORP.example.com", profileID: "work")) {
            XCTAssertEqual($0 as? DNSSettings.ExceptionError, .duplicate)
        }
        XCTAssertNoThrow(try dns.addException(domain: "lan"), "single-label private names are allowed, as the proxy allows them")
        XCTAssertNoThrow(try dns.addException(domain: "_srv.local"))
        for bad in ["bad domain!", "-x.com", "a..b", "", String(repeating: "a", count: 64) + ".com", "bücher.de", "ｅxample.com", "example\u{3002}com"] {
            XCTAssertThrowsError(try dns.addException(domain: bad), bad) { XCTAssertEqual($0 as? DNSSettings.ExceptionError, .invalidDomain) }
        }
        XCTAssertThrowsError(try dns.addException(domain: "x.com", plainServer: "dns.example.net")) {
            XCTAssertEqual($0 as? DNSSettings.ExceptionError, .invalidServer)
        }
        XCTAssertThrowsError(try dns.addException(domain: "y.com", profileID: "bad\u{7}id")) {
            XCTAssertEqual($0 as? DNSSettings.ExceptionError, .invalidProfile)
        }
        XCTAssertNoThrow(try dns.addException(domain: "v6.example.com", plainServer: "2001:db8::53"))
    }
    func testLimitIsEnforced() throws {
        var dns = DNSSettings()
        for i in 0..<DNSSettings.maximumExceptions { try dns.addException(domain: "h\(i).example.com") }
        XCTAssertThrowsError(try dns.addException(domain: "one-more.example.com")) { XCTAssertEqual($0 as? DNSSettings.ExceptionError, .tooMany) }
    }
    func testProfileModesExcludeEachOtherAndDriveEncryptionState() {
        var dns = DNSSettings()
        dns.enabled = true
        XCTAssertEqual(dns.mode(forProfile: "p"), .base)
        dns.setMode(.encryptionOff, forProfile: "p")
        XCTAssertEqual(dns.mode(forProfile: "p"), .encryptionOff)
        XCTAssertFalse(dns.isEncrypting(activeProfileID: "p"))
        XCTAssertTrue(dns.isEncrypting(activeProfileID: "other"))
        dns.setMode(.ownResolver, forProfile: "p")
        XCTAssertEqual(dns.mode(forProfile: "p"), .ownResolver)
        XCTAssertTrue(dns.disabledInProfiles.isEmpty)
        XCTAssertTrue(dns.isEncrypting(activeProfileID: "p"))
        dns.profileResolvers["p"]?.primary = DNSResolverChoice(dnsProtocol: .udp, host: "192.0.2.1")
        XCTAssertFalse(dns.isEncrypting(activeProfileID: "p"), "an unencrypted own resolver is not encryption")
        dns.setMode(.base, forProfile: "p")
        XCTAssertTrue(dns.profileResolvers.isEmpty && dns.disabledInProfiles.isEmpty)
    }
    func testProblemsUseTheProxysRules() throws {
        var dns = DNSSettings()
        dns.enabled = true
        XCTAssertTrue(dns.problems().isEmpty)
        dns.exceptions = [
            DNSException(domain: "ok.example.com"), DNSException(domain: "ok.example.com"), DNSException(domain: "bad domain"),
            DNSException(domain: "x.com", plainServer: "nope"), DNSException(domain: "y.com", profileID: "gone")
        ]
        let p = dns.problems(knownProfileIDs: ["work"])
        XCTAssertEqual(p.count, 4)
        XCTAssertTrue(p.contains { $0.contains("listed twice") })
        XCTAssertTrue(p.contains { $0.contains("no longer exists") })
        dns.exceptions = []
        dns.disabledInProfiles = ["a"]
        dns.profileResolvers = ["a": DNSProfileResolver(primary: DNSResolverChoice(preset: "Quad9", dnsProtocol: .https))]
        XCTAssertTrue(dns.problems().contains { $0.contains("cannot both") })
        dns.disabledInProfiles = []
        dns.profileResolvers = ["a": DNSProfileResolver(primary: DNSResolverChoice(dnsProtocol: .tls, host: ""))]
        XCTAssertTrue(dns.problems().contains { $0.contains("Profile a primary resolver") })
    }
    func testBootstrapAddressForDoHAndDoT() {
        var doh = DNSResolverChoice(dnsProtocol: .https, host: "dns.example.net", url: "https://dns.example.net/dns-query", bootstrapAddress: "192.0.2.7")
        XCTAssertTrue(doh.validate().isEmpty, "DoH takes a bootstrap address")
        XCTAssertEqual(doh.effectiveBootstrap, "192.0.2.7")
        XCTAssertEqual(doh.serverName, "dns.example.net")
        doh.bootstrapAddress = "not an ip"
        XCTAssertFalse(doh.validate().isEmpty)
        let dot = DNSResolverChoice(dnsProtocol: .tls, host: "dns.example.net", bootstrapAddress: "2001:db8::7")
        XCTAssertTrue(dot.validate().isEmpty)
        XCTAssertFalse(
            DNSResolverChoice(dnsProtocol: .tls, host: "192.0.2.9", bootstrapAddress: "192.0.2.7").validate().isEmpty, "a bootstrap address is for names only")
        XCTAssertEqual(DNSResolverChoice(preset: "Quad9", dnsProtocol: .https).effectiveBootstrap, "9.9.9.9")
    }
    func testOldSettingsFilesStillDecode() throws {
        let old = Data(
            """
            {"enabled": true, "primary": {"preset": "Quad9", "dnsProtocol": "https", "host": "", "spkiBase64": "", "url": ""}, \
            "exceptions": [{"id": "1", "domain": "a.example.com", "plainServer": ""}], \
            "disabledInProfiles": ["p"], "testDomainIsCustom": false, "testDomain": ""}
            """.utf8)
        let dns = try JSONDecoder().decode(DNSSettings.self, from: old)
        XCTAssertTrue(dns.enabled)
        XCTAssertNil(dns.exceptions[0].profileID)
        XCTAssertEqual(dns.disabledInProfiles, ["p"])
        XCTAssertTrue(dns.profileResolvers.isEmpty)
    }
}
