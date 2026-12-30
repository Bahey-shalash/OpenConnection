import DNSResolver
import Foundation
import Testing

@testable import DNSProxyCore

/// `DNSProxySettings`: the stored form of the proxy's configuration, its strict decoder, and the exceptions and profiles it carries.
struct DNSProxySettingsTests {
    /// A change to a good settings dictionary that the strict decoder must refuse, named for what is wrong with the result.
    struct InvalidChange: Sendable, CustomTestStringConvertible {
        let label: String
        let change: @Sendable (inout [String: Any]) -> Void
        init(_ label: String, _ change: @escaping @Sendable (inout [String: Any]) -> Void) {
            self.label = label
            self.change = change
        }
        var testDescription: String { label }
    }

    private func dohResolver() throws -> ResolverEndpoint {
        try ResolverEndpoint(
            kind: .https, host: "dns.example", port: 443, url: URL(string: "https://dns.example/dns-query")!, spkiSHA256: Data(repeating: 0xAB, count: 32))
    }
    private func exceptionSettings() throws -> DNSProxySettings {
        var settings = DNSProxySettings(source: .explicit(primary: encryptedPrimary, secondary: encryptedSecondary))
        settings.exceptions = [rule("corp.example"), rule("lab.example", server: "192.0.2.53"), rule("corp.example", server: "2001:db8::53", profile: "work")]
        settings.profiles = ["travel": .encryptionOff, "work": .resolver(primary: workPrimary, secondary: encryptedSecondary)]
        settings.activeProfile = "work"
        return settings
    }

    // MARK: round trips

    @Test("encrypted resolvers round-trip through a property list")
    func encryptedResolversRoundTripThroughAPropertyList() throws {
        var settings = DNSProxySettings(
            source: .explicit(primary: try dohResolver(), secondary: try ResolverEndpoint(kind: .tls, host: "192.0.2.8", serverName: "dot.example")))
        settings.secondaryDelay = 0.35
        settings.queryTimeout = 4
        settings.recordAttribution = false
        settings.maximumUDPPayload = 1400
        let data = try PropertyListSerialization.data(fromPropertyList: settings.dictionary(), format: .binary, options: 0)
        let decoded = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        #expect(try DNSProxySettings(dictionary: decoded) == settings)
    }

    /// The service stores the settings as JSON, which has no data type: the pin travels as base64 and comes back identical.
    @Test("pinned settings survive the JSON form stored with the service")
    func pinnedSettingsSurviveTheJSONFormStoredWithTheService() throws {
        let settings = DNSProxySettings(source: .explicit(primary: try dohResolver(), secondary: nil))
        let decoded = try #require(try JSONSerialization.jsonObject(with: try settings.jsonData()) as? [String: Any])
        #expect(try DNSProxySettings(dictionary: decoded) == settings)
    }

    @Test("exceptions, profiles and a bootstrap address round-trip through a property list")
    func exceptionsProfilesAndBootstrapRoundTripThroughAPropertyList() throws {
        let original = try exceptionSettings()
        let data = try PropertyListSerialization.data(fromPropertyList: original.dictionary(), format: .binary, options: 0)
        let decoded = try DNSProxySettings(dictionary: PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        #expect(decoded == original)
        #expect(decoded.profiles["work"] == .resolver(primary: workPrimary, secondary: encryptedSecondary))
        #expect(decoded.routingTable.decide(name: dom("x.corp.example"), activeProfile: decoded.activeProfile).target == .plain(endpoint(.udp, "2001:db8::53")))
        // Settings without these keys stay valid and behave as before.
        #expect(try DNSProxySettings(dictionary: DNSProxySettings(source: .system).dictionary()).routingTable == DNSRoutingTable(base: .system))
    }

    @Test("a system source decodes with the default secondary delay and attribution on")
    func systemSourceAndDefaults() throws {
        let settings = DNSProxySettings(source: .system)
        let decoded = try DNSProxySettings(dictionary: settings.dictionary())
        #expect(decoded.source == .system)
        #expect(decoded.secondaryDelay == 0.2)
        #expect(decoded.recordAttribution)
    }

    // MARK: refusing to start without settings

    @Test("a missing or unconfigured proxy refuses to start instead of picking a resolver")
    func missingOrUnconfiguredProxyRefusesToStartInsteadOfPickingAResolver() {
        #expect(throws: DNSProxySettingsError.missing) { try DNSProxySettings(dictionary: nil) }
        #expect(throws: DNSProxySettingsError.missing) { try DNSProxySettings(dictionary: [:]) }
    }

    /// Pins invariants.md N18: the options the provider builds when no settings are stored start the proxy in system-resolver mode.
    /// (The provider's `startProxy` itself needs the signed bundle metadata and the NetworkExtension entitlement, so only the
    /// fallback value it passes to `start(options:)` is reachable.)
    /// Pins invariants.md N18: the options the provider builds when no settings are stored start the proxy in system-resolver mode.
    /// (The provider's `startProxy` itself needs the signed bundle metadata and the NetworkExtension entitlement, so only the
    /// fallback value it passes to `start(options:)` is reachable.)
    @Test("the boot fallback options run in system-resolver mode")
    func theBootFallbackOptionsRunInSystemResolverMode() throws {
        let options = [DNSProxySettings.optionsKey: DNSProxySettings(source: .system).dictionary()]
        let settings = try DNSProxySettings(options: options)
        #expect(settings.source == .system)
        #expect(settings.routingTable.base == .system)
        #expect(settings.recordAttribution, "names are still attributed")
        #expect(settings.exceptions.isEmpty)
        #expect(throws: DNSProxySettingsError.missing) { try DNSProxySettings(options: nil) }
    }

    // MARK: strict validation

    private func encryptedSettings() throws -> DNSProxySettings {
        DNSProxySettings(source: .explicit(primary: try ResolverEndpoint(kind: .tls, host: "192.0.2.1", serverName: "dot.example"), secondary: nil))
    }

    @Test("the strict decoder accepts the good settings the invalid ones are made from")
    func strictDecoderAcceptsTheGoodSettings() throws {
        let good = try encryptedSettings().dictionary()
        #expect(throws: Never.self) { try DNSProxySettings(dictionary: good) }
    }

    @Test(
        "the strict decoder rejects unknown, malformed and unsafe values",
        arguments: [
            InvalidChange("unknown key") { $0["resolver"] = "x" },
            InvalidChange("wrong schema") { $0["schema"] = 2 },
            InvalidChange("bool as number") { $0["flowIdleTimeoutSeconds"] = true },
            InvalidChange("fractional number") { $0["queryTimeoutMilliseconds"] = 5000.5 },
            InvalidChange("timeout too small") { $0["queryTimeoutMilliseconds"] = 10 },
            InvalidChange("timeout below delay") {
                $0["queryTimeoutMilliseconds"] = 300
                $0["secondaryDelayMilliseconds"] = 400
            },
            InvalidChange("payload too small") { $0["maximumUDPPayload"] = 100 },
            InvalidChange("flow limit zero") { $0["maximumConcurrentFlows"] = 0 },
            InvalidChange("attribution not bool") { $0["recordAttribution"] = "yes" },
            InvalidChange("no source") { $0.removeValue(forKey: "source") },
            InvalidChange("no primary") { $0.removeValue(forKey: "primary") },
            InvalidChange("system with resolvers") { $0["source"] = "system" },
            InvalidChange("unknown protocol") { $0["primary"] = ["protocol": "carrier-pigeon", "host": "192.0.2.1"] },
            InvalidChange("plaintext DoH") { $0["primary"] = ["protocol": "https", "host": "dns.example", "url": "http://dns.example/dns-query"] },
            InvalidChange("credentials in URL") { $0["primary"] = ["protocol": "https", "host": "dns.example", "url": "https://u:p@dns.example/q"] },
            InvalidChange("short SPKI pin") { $0["primary"] = ["protocol": "tls", "host": "192.0.2.1", "spkiSHA256": Data([1, 2])] },
            InvalidChange("pin on cleartext") { $0["primary"] = ["protocol": "udp", "host": "192.0.2.1", "spkiSHA256": Data(repeating: 1, count: 32)] },
            InvalidChange("port out of range") { $0["primary"] = ["protocol": "tls", "host": "192.0.2.1", "port": 70_000] },
            InvalidChange("unknown resolver key") { $0["primary"] = ["protocol": "tls", "host": "192.0.2.1", "verify": false] },
            InvalidChange("secondary not a dictionary") { $0["secondary"] = "192.0.2.2" },
            InvalidChange("plain UDP server") { $0["primary"] = ["protocol": "udp", "host": "192.0.2.1"] },
            InvalidChange("plain TCP server") { $0["primary"] = ["protocol": "tcp", "host": "192.0.2.1"] },
            InvalidChange("plain backup server") { $0["secondary"] = ["protocol": "udp", "host": "192.0.2.2"] }
        ])
    func strictValidationRejectsUnknownMalformedAndUnsafeValues(row: InvalidChange) throws {
        var changed = try encryptedSettings().dictionary()
        row.change(&changed)
        #expect(throws: DNSProxySettingsError.self, "\(row.label)") { try DNSProxySettings(dictionary: changed) }
    }

    @Test("the strict decoder accepts the good settings with exceptions and profiles")
    func strictDecoderAcceptsTheGoodSettingsWithExceptionsAndProfiles() throws {
        let good = try exceptionSettings().dictionary()
        #expect(throws: Never.self) { try DNSProxySettings(dictionary: good) }
    }

    @Test(
        "the strict decoder rejects bad exception, profile and bootstrap keys",
        arguments: [
            InvalidChange("exceptions not a list") { $0["exceptions"] = "corp.example" },
            InvalidChange("exception without domain") { $0["exceptions"] = [["server": "192.0.2.1"]] },
            InvalidChange("exception unknown key") { $0["exceptions"] = [["domain": "a.example", "regex": ".*"]] },
            InvalidChange("exception bad domain") { $0["exceptions"] = [["domain": "bad domain"]] },
            InvalidChange("exception server is a name") { $0["exceptions"] = [["domain": "a.example", "server": "dns.example"]] },
            InvalidChange("exception server not a string") { $0["exceptions"] = [["domain": "a.example", "server": 5]] },
            InvalidChange("exception profile empty") { $0["exceptions"] = [["domain": "a.example", "profile": ""]] },
            InvalidChange("duplicate exception") { $0["exceptions"] = [["domain": "a.example"], ["domain": "A.example."]] },
            InvalidChange("too many exceptions") { $0["exceptions"] = (0...DNSProxySettings.maximumExceptions).map { ["domain": "d\($0).example"] } },
            InvalidChange("profile unknown mode") { $0["profiles"] = ["x": ["mode": "bypass"]] },
            InvalidChange("profile off with resolver") {
                $0["profiles"] = ["x": ["mode": "encryptionOff", "primary": ["protocol": "tls", "host": "192.0.2.1"]]]
            },
            InvalidChange("profile resolver without primary") { $0["profiles"] = ["x": ["mode": "resolver"]] },
            InvalidChange("profile resolver bad endpoint") {
                $0["profiles"] = ["x": ["mode": "resolver", "primary": ["protocol": "carrier-pigeon", "host": "h"]]]
            },
            InvalidChange("plain server of a profile") {
                $0["profiles"] = ["x": ["mode": "resolver", "primary": ["protocol": "udp", "host": "192.0.2.1"]]]
            },
            InvalidChange("plain backup server of a profile") {
                let encrypted = ["protocol": "tls", "host": "192.0.2.1"]
                $0["profiles"] = ["x": ["mode": "resolver", "primary": encrypted, "secondary": ["protocol": "tcp", "host": "192.0.2.2"]]]
            },
            InvalidChange("profile id empty") { $0["profiles"] = ["": ["mode": "encryptionOff"]] },
            InvalidChange("profiles not a dictionary") { $0["profiles"] = ["x"] },
            InvalidChange("active profile wrong type") { $0["activeProfile"] = 3 },
            InvalidChange("active profile empty") { $0["activeProfile"] = "" },
            InvalidChange("bootstrap on DoT") { $0["primary"] = ["protocol": "tls", "host": "192.0.2.1", "bootstrapAddress": "192.0.2.2"] },
            InvalidChange("bootstrap not numeric") {
                $0["primary"] = ["protocol": "https", "host": "doh.example", "url": "https://doh.example/q", "bootstrapAddress": "x.example"]
            },
            InvalidChange("bootstrap not a string") {
                $0["primary"] = ["protocol": "https", "host": "doh.example", "url": "https://doh.example/q", "bootstrapAddress": 4]
            }
        ])
    func strictValidationOfExceptionAndProfileKeys(row: InvalidChange) throws {
        var changed = try exceptionSettings().dictionary()
        row.change(&changed)
        #expect(throws: DNSProxySettingsError.self, "\(row.label)") { try DNSProxySettings(dictionary: changed) }
    }

    // MARK: fingerprint

    @Test("the fingerprint survives storing the settings, ignores the active profile and changes with everything else")
    func theFingerprintNamesTheSettings() throws {
        let settings = try exceptionSettings()
        let fingerprint = try #require(settings.fingerprint)
        #expect(fingerprint.count == 64)
        let stored = try JSONSerialization.jsonObject(with: settings.jsonData()) as? [String: Any]
        #expect(try DNSProxySettings(dictionary: stored).fingerprint == fingerprint, "the proxy reads what the app stored")
        var changed = settings
        changed.activeProfile = "another"
        #expect(changed.fingerprint == fingerprint, "a running proxy follows the profile by itself")
        changed = settings
        changed.exceptions.removeLast()
        #expect(changed.fingerprint != fingerprint)
        #expect(DNSProxySettings(source: .system).fingerprint != fingerprint)
    }
}
