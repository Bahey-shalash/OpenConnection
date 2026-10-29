import XCTest
import Foundation
import NetworkExtension
import DNSResolver
@testable import DNSProxyCore
@testable import FilterPlatform

final class DNSProxySettingsTests: XCTestCase {
    private func doh() throws -> ResolverEndpoint {
        try ResolverEndpoint(
            kind: .https, host: "dns.example", port: 443, url: URL(string: "https://dns.example/dns-query")!, spkiSHA256: Data(repeating: 0xAB, count: 32))
    }
    func testEncryptedResolversRoundTripThroughAPropertyList() throws {
        var settings = DNSProxySettings(
            source: .explicit(primary: try doh(), secondary: try ResolverEndpoint(kind: .tls, host: "192.0.2.8", serverName: "dot.example")))
        settings.secondaryDelay = 0.35
        settings.queryTimeout = 4
        settings.recordAttribution = false
        settings.maximumUDPPayload = 1400
        let data = try PropertyListSerialization.data(fromPropertyList: settings.dictionary(), format: .binary, options: 0)
        let decoded = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        XCTAssertEqual(try DNSProxySettings(dictionary: decoded), settings)
    }
    /// The service stores the settings as JSON, which has no data type: the pin travels as base64 and comes back identical.
    func testPinnedSettingsSurviveTheJSONFormStoredWithTheService() throws {
        let settings = DNSProxySettings(source: .explicit(primary: try doh(), secondary: nil))
        let decoded = try XCTUnwrap(try JSONSerialization.jsonObject(with: try settings.jsonData()) as? [String: Any])
        XCTAssertEqual(try DNSProxySettings(dictionary: decoded), settings)
    }
    func testSystemSourceAndDefaults() throws {
        let settings = DNSProxySettings(source: .system)
        let decoded = try DNSProxySettings(dictionary: settings.dictionary())
        XCTAssertEqual(decoded.source, .system)
        XCTAssertEqual(decoded.secondaryDelay, 0.2)
        XCTAssertTrue(decoded.recordAttribution)
    }
    func testMissingOrUnconfiguredProxyRefusesToStartInsteadOfPickingAResolver() {
        XCTAssertThrowsError(try DNSProxySettings(dictionary: nil)) { XCTAssertEqual($0 as? DNSProxySettingsError, .missing) }
        XCTAssertThrowsError(try DNSProxySettings(dictionary: [:])) { XCTAssertEqual($0 as? DNSProxySettingsError, .missing) }
    }
    func testStrictValidationRejectsUnknownMalformedAndUnsafeValues() throws {
        let good = DNSProxySettings(source: .explicit(primary: try ResolverEndpoint(kind: .udp, host: "192.0.2.1"), secondary: nil)).dictionary()
        func mutated(_ change: (inout [String: Any]) -> Void) -> [String: Any] {
            var copy = good
            change(&copy)
            return copy
        }
        let bad: [(String, [String: Any])] = [
            ("unknown key", mutated { $0["resolver"] = "x" }),
            ("wrong schema", mutated { $0["schema"] = 2 }),
            ("bool as number", mutated { $0["flowIdleTimeoutSeconds"] = true }),
            ("fractional number", mutated { $0["queryTimeoutMilliseconds"] = 5000.5 }),
            ("timeout too small", mutated { $0["queryTimeoutMilliseconds"] = 10 }),
            (
                "timeout below delay",
                mutated {
                    $0["queryTimeoutMilliseconds"] = 300
                    $0["secondaryDelayMilliseconds"] = 400
                }
            ),
            ("payload too small", mutated { $0["maximumUDPPayload"] = 100 }),
            ("flow limit zero", mutated { $0["maximumConcurrentFlows"] = 0 }),
            ("attribution not bool", mutated { $0["recordAttribution"] = "yes" }),
            ("no source", mutated { $0.removeValue(forKey: "source") }),
            ("no primary", mutated { $0.removeValue(forKey: "primary") }),
            ("system with resolvers", mutated { $0["source"] = "system" }),
            ("unknown protocol", mutated { $0["primary"] = ["protocol": "carrier-pigeon", "host": "192.0.2.1"] }),
            ("plaintext DoH", mutated { $0["primary"] = ["protocol": "https", "host": "dns.example", "url": "http://dns.example/dns-query"] }),
            ("credentials in URL", mutated { $0["primary"] = ["protocol": "https", "host": "dns.example", "url": "https://u:p@dns.example/q"] }),
            ("short SPKI pin", mutated { $0["primary"] = ["protocol": "tls", "host": "192.0.2.1", "spkiSHA256": Data([1, 2])] }),
            ("pin on cleartext", mutated { $0["primary"] = ["protocol": "udp", "host": "192.0.2.1", "spkiSHA256": Data(repeating: 1, count: 32)] }),
            ("port out of range", mutated { $0["primary"] = ["protocol": "udp", "host": "192.0.2.1", "port": 70_000] }),
            ("unknown resolver key", mutated { $0["primary"] = ["protocol": "udp", "host": "192.0.2.1", "verify": false] }),
            ("secondary not a dictionary", mutated { $0["secondary"] = "192.0.2.2" })
        ]
        XCTAssertNoThrow(try DNSProxySettings(dictionary: good))
        for (label, dictionary) in bad {
            XCTAssertThrowsError(try DNSProxySettings(dictionary: dictionary), label) { XCTAssertTrue($0 is DNSProxySettingsError, label) }
        }
    }

    func testSystemResolverMappingUsesOnlyAdvertisedServersAndNames() throws {
        let cleartext = NEDNSSettings(servers: ["192.0.2.1", "192.0.2.2", "192.0.2.1"])
        let mapped = try DNSProxySystemResolvers.endpoints(from: [cleartext])
        XCTAssertEqual(mapped.primary, try ResolverEndpoint(kind: .udp, host: "192.0.2.1"))
        XCTAssertEqual(mapped.secondary, try ResolverEndpoint(kind: .udp, host: "192.0.2.2"))
        let tls = NEDNSOverTLSSettings(servers: ["2001:db8::53"])
        tls.serverName = "dot.example"
        let https = NEDNSOverHTTPSSettings(servers: ["192.0.2.9"])
        https.serverURL = URL(string: "https://doh.example/dns-query")
        let encrypted = try DNSProxySystemResolvers.endpoints(from: [tls, https])
        XCTAssertEqual(encrypted.primary, try ResolverEndpoint(kind: .tls, host: "2001:db8::53", serverName: "dot.example"))
        XCTAssertEqual(encrypted.secondary?.kind, .https)
        XCTAssertEqual(encrypted.secondary?.host, "doh.example")
        XCTAssertThrowsError(try DNSProxySystemResolvers.endpoints(from: nil)) { XCTAssertEqual($0 as? DNSProxyError, .noUsableSystemResolver) }
        // The global configuration fallback: plain DNS, first two distinct usable servers, scoped link-local accepted.
        let global = try DNSProxySystemResolvers.endpoints(fromServers: ["fe80::21c:42ff:fe00:18%en0", "not an address", "10.211.55.1", "10.211.55.1"])
        XCTAssertEqual(global.primary.host, "10.211.55.1")
        XCTAssertEqual(global.secondary?.host, "fe80::21c:42ff:fe00:18%en0", "routable addresses come first")
        XCTAssertEqual(global.primary.kind, .udp)
        XCTAssertThrowsError(try DNSProxySystemResolvers.endpoints(fromServers: []))
        XCTAssertThrowsError(try DNSProxySystemResolvers.endpoints(from: [NEDNSSettings(servers: ["not an address!"])]))
    }
}
