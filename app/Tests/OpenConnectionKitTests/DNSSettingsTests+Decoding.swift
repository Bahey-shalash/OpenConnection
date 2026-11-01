@testable import OpenConnectionKit
import Foundation
import Testing

/// The stored `dns` section: a missing `secondary` is the default resolver, a stored "none" stays none.
extension DNSSettingsTests {
    private func decode(_ json: String) throws -> DNSSettings { try JSONDecoder().decode(DNSSettings.self, from: Data(json.utf8)) }

    /// BUG-MDL-01 follow-up: a `dns` section written before `secondary` existed takes the default Cloudflare resolver.
    @Test("a section without a secondary takes the default resolver")
    func sectionWithoutSecondaryTakesTheDefaultResolver() throws {
        let section = try decode(#"{"enabled":true}"#)
        #expect(section.secondary == DNSSettings().secondary)
        #expect(section.secondary?.preset == "Cloudflare")
        #expect(section.enabled)
    }

    /// Removing the secondary resolver is a choice: it is stored as an explicit null and survives a reload.
    @Test("no secondary is stored and read back")
    func noSecondaryIsStoredAndReadBack() throws {
        var dns = DNSSettings()
        dns.secondary = nil
        let data = try JSONEncoder().encode(dns)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["secondary"] is NSNull, "the key is present with null")
        #expect(try JSONDecoder().decode(DNSSettings.self, from: data).secondary == nil)
        var settings = AppSettings()
        settings.dns.secondary = nil
        #expect(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings)) == settings)
    }

    /// A resolver choice missing a key takes that key's default instead of rejecting the whole section.
    @Test("a resolver choice missing keys takes their defaults")
    func resolverChoiceMissingKeysTakesTheirDefaults() throws {
        let section = try decode(#"{"primary":{"preset":"Quad9"}}"#)
        #expect(section.primary == DNSResolverChoice(preset: "Quad9", dnsProtocol: .https))
    }
}
