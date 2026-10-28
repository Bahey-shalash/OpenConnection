import XCTest
@testable import OpenConnectionKit

/// The stored `dns` section: a missing `secondary` is the default resolver, a stored "none" stays none.
final class DNSSettingsDecodingTests: XCTestCase {
    private func decode(_ json: String) throws -> DNSSettings { try JSONDecoder().decode(DNSSettings.self, from: Data(json.utf8)) }

    /// BUG-MDL-01 follow-up: a `dns` section written before `secondary` existed takes the default Cloudflare resolver.
    func testASectionWithoutSecondaryTakesTheDefaultResolver() throws {
        let section = try decode(#"{"enabled":true}"#)
        XCTAssertEqual(section.secondary, DNSSettings().secondary)
        XCTAssertEqual(section.secondary?.preset, "Cloudflare")
        XCTAssertTrue(section.enabled)
    }

    /// Removing the secondary resolver is a choice: it is stored as an explicit null and survives a reload.
    func testNoSecondaryIsStoredAndReadBack() throws {
        var dns = DNSSettings()
        dns.secondary = nil
        let data = try JSONEncoder().encode(dns)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertTrue(object["secondary"] is NSNull, "the key is present with null")
        XCTAssertNil(try JSONDecoder().decode(DNSSettings.self, from: data).secondary)
        var settings = AppSettings()
        settings.dns.secondary = nil
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings)), settings)
    }

    /// A resolver choice missing a key takes that key's default instead of rejecting the whole section.
    func testAResolverChoiceMissingKeysTakesTheirDefaults() throws {
        let section = try decode(#"{"primary":{"preset":"Quad9"}}"#)
        XCTAssertEqual(section.primary, DNSResolverChoice(preset: "Quad9", dnsProtocol: .https))
    }
}
