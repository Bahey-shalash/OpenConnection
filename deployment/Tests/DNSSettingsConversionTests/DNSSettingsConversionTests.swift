import XCTest
import Foundation
import DNSResolver
import OpenConnectionKit
@testable import FilterPlatform
@testable import DNSSettingsConversion

final class DNSSettingsConversionTests: XCTestCase {
    private func enabled() -> DNSSettings {
        var settings = DNSSettings()
        settings.enabled = true
        return settings
    }

    /// Encryption off still runs the proxy for name attribution, but only towards the system's resolvers. Exceptions and per-profile
    /// resolvers the user kept for when encryption is on are not applied.
    func testEncryptionOffAttributesNamesThroughTheSystemResolversOnly() throws {
        var app = DNSSettings()
        try app.addException(domain: "lab.example", plainServer: "192.0.2.53")
        app.disabledInProfiles = ["travel"]
        let settings = try DNSProxySettings(appSettings: app, activeProfile: "travel")
        XCTAssertEqual(settings.source, .system)
        XCTAssertTrue(settings.recordAttribution)
        XCTAssertTrue(settings.exceptions.isEmpty)
        XCTAssertTrue(settings.profiles.isEmpty)
        XCTAssertEqual(settings.activeProfile, "travel")
        XCTAssertEqual(settings.routingTable.decide(name: DNSDomain("www.example.com")!, activeProfile: nil).target, .system)
        XCTAssertEqual(settings.routingTable.decide(name: DNSDomain("www.lab.example")!, activeProfile: nil).target, .system)
    }

    func testExceptionsBecomeAllProfileRulesWithOptionalPlainServer() throws {
        var app = enabled()
        try app.addException(domain: "Corp.Example")
        try app.addException(domain: "lab.example", plainServer: "192.0.2.53")
        let settings = try DNSProxySettings(appSettings: app)
        XCTAssertEqual(settings.exceptions.map { $0.domain.description }, ["corp.example", "lab.example"])
        XCTAssertNil(settings.exceptions[0].server, "blank server means the system resolver")
        XCTAssertEqual(settings.exceptions[1].server, try ResolverEndpoint(kind: .udp, host: "192.0.2.53"))
        XCTAssertTrue(settings.exceptions.allSatisfy { $0.profile == nil })
        guard case .explicit = settings.source else { return XCTFail("expected explicit resolvers") }
        XCTAssertNil(settings.activeProfile)
        XCTAssertTrue(settings.profiles.isEmpty)
    }

    func testDisableInProfileAndActiveProfileAreCarried() throws {
        var app = enabled()
        app.disabledInProfiles = ["travel", "cafe"]
        let settings = try DNSProxySettings(appSettings: app, activeProfile: "travel")
        XCTAssertEqual(settings.profiles, ["travel": .encryptionOff, "cafe": .encryptionOff])
        XCTAssertEqual(settings.activeProfile, "travel")
        XCTAssertEqual(settings.routingTable.decide(name: DNSDomain("www.example.com")!, activeProfile: settings.activeProfile).target, .system)
        XCTAssertEqual(settings.routingTable.decide(name: DNSDomain("www.example.com")!, activeProfile: "home").reason, .base)
    }

    func testAnInvalidExceptionOrProfileIsRejectedNotDropped() {
        var app = enabled()
        app.exceptions = [DNSException(domain: "bad domain")]
        XCTAssertThrowsError(try DNSProxySettings(appSettings: app)) { XCTAssertEqual($0 as? DNSSettingsConversionError, .invalidException("bad domain")) }
        app = enabled()
        app.exceptions = [DNSException(domain: "ok.example", plainServer: "dns.example")]
        XCTAssertThrowsError(try DNSProxySettings(appSettings: app))
        app = enabled()
        app.disabledInProfiles = [""]
        XCTAssertThrowsError(try DNSProxySettings(appSettings: app))
    }

    func testDoHPresetKeepsTheURLHostAndCarriesTheBootstrapAddress() throws {
        var app = enabled()
        app.primary = DNSResolverChoice(preset: "Quad9", dnsProtocol: .https)
        app.secondary = nil
        guard case .explicit(let primary, _) = try DNSProxySettings(appSettings: app).source else { return XCTFail() }
        XCTAssertEqual(primary.kind, .https)
        XCTAssertEqual(primary.host, "dns.quad9.net")
        XCTAssertEqual(primary.url?.absoluteString, "https://dns.quad9.net/dns-query")
        XCTAssertEqual(primary.bootstrapAddress, "9.9.9.9", "the preset's published address is used, so the first lookup needs no DNS")
    }

    func testDoTPresetConnectsToTheBootstrapAddressAndAuthenticatesTheName() throws {
        var app = enabled()
        app.primary = DNSResolverChoice(preset: "Quad9", dnsProtocol: .tls)
        app.secondary = nil
        guard case .explicit(let primary, _) = try DNSProxySettings(appSettings: app).source else { return XCTFail() }
        XCTAssertEqual(primary.host, "9.9.9.9")
        XCTAssertEqual(primary.serverName, "dns.quad9.net")
        XCTAssertNil(primary.bootstrapAddress)
    }

    func testCustomDoHWithPinAndUserBootstrapSurvivesThePropertyListRoundTrip() throws {
        var app = enabled()
        let pin = Data(repeating: 0x5a, count: 32)
        app.primary = DNSResolverChoice(
            dnsProtocol: .https, host: "doh.corp.example", port: 8443, spkiBase64: pin.base64EncodedString(), url: "https://doh.corp.example:8443/dns-query",
            bootstrapAddress: "192.0.2.44")
        app.secondary = nil
        try app.addException(domain: "corp.example", plainServer: "192.0.2.53")
        app.disabledInProfiles = ["travel"]
        let settings = try DNSProxySettings(appSettings: app, activeProfile: "work")
        guard case .explicit(let primary, _) = settings.source else { return XCTFail() }
        XCTAssertEqual(primary.bootstrapAddress, "192.0.2.44")
        XCTAssertEqual(primary.spkiSHA256, pin)
        XCTAssertEqual(primary.port, 8443)
        let data = try PropertyListSerialization.data(fromPropertyList: settings.providerConfiguration(), format: .binary, options: 0)
        let decoded = try DNSProxySettings(options: PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(decoded, settings)
    }

    func testExceptionScopeIsKeptPerProfile() throws {
        var app = enabled()
        try app.addException(domain: "corp.example", plainServer: "192.0.2.53")
        try app.addException(domain: "corp.example", plainServer: "192.0.2.99", profileID: "work")
        try app.addException(domain: "lab.example", profileID: "home")
        let settings = try DNSProxySettings(appSettings: app, activeProfile: "work")
        XCTAssertEqual(settings.exceptions.map(\.profile), [nil, "work", "home"])
        let name = DNSDomain("www.corp.example")!
        let inWork = settings.routingTable.decide(name: name, activeProfile: "work")
        XCTAssertEqual(inWork.target, .plain(try ResolverEndpoint(kind: .udp, host: "192.0.2.99")), "the work-specific exception beats the all-profiles one")
        let inHome = settings.routingTable.decide(name: name, activeProfile: "home")
        XCTAssertEqual(inHome.target, .plain(try ResolverEndpoint(kind: .udp, host: "192.0.2.53")))
        let labElsewhere = settings.routingTable.decide(name: DNSDomain("a.lab.example")!, activeProfile: "work")
        XCTAssertEqual(labElsewhere.reason, .base, "an exception scoped to another profile does not apply")
    }

    func testProfileResolversBecomePerProfileOverridesWithBootstrap() throws {
        var app = enabled()
        app.profileResolvers["work"] = DNSProfileResolver(
            primary: DNSResolverChoice(preset: "Cloudflare", dnsProtocol: .https),
            secondary: DNSResolverChoice(dnsProtocol: .tls, host: "dot.corp.example", bootstrapAddress: "192.0.2.77"))
        app.disabledInProfiles = ["cafe"]
        let settings = try DNSProxySettings(appSettings: app, activeProfile: "work")
        guard case .resolver(let primary, let secondary)? = settings.profiles["work"] else { return XCTFail("expected a resolver override") }
        XCTAssertEqual(primary.kind, .https)
        XCTAssertEqual(primary.host, "cloudflare-dns.com")
        XCTAssertEqual(primary.bootstrapAddress, "1.1.1.1")
        XCTAssertEqual(secondary?.kind, .tls)
        XCTAssertEqual(secondary?.host, "192.0.2.77")
        XCTAssertEqual(secondary?.serverName, "dot.corp.example")
        XCTAssertEqual(settings.profiles["cafe"], .encryptionOff)
        // Routing: the work profile's own resolver, the base elsewhere, nothing encrypted in the cafe.
        let name = DNSDomain("www.example.com")!
        guard case .encrypted(let routed, _) = settings.routingTable.decide(name: name, activeProfile: "work").target else { return XCTFail() }
        XCTAssertEqual(routed.host, "cloudflare-dns.com")
        XCTAssertEqual(settings.routingTable.decide(name: name, activeProfile: "cafe").target, .system)
        XCTAssertEqual(settings.routingTable.decide(name: name, activeProfile: "home").reason, .base)
        // And it survives the property list the OS hands the extension.
        let data = try PropertyListSerialization.data(fromPropertyList: settings.providerConfiguration(), format: .binary, options: 0)
        XCTAssertEqual(try DNSProxySettings(options: PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]), settings)
    }

    func testBootstrapIsCarriedForEveryEncryptedProtocolIncludingDoH() throws {
        for (proto, expectsConnectHost) in [(DNSProtocolChoice.https, "dns.example"), (.tls, "192.0.2.10"), (.quic, "192.0.2.10")] {
            var app = enabled()
            app.secondary = nil
            app.primary = DNSResolverChoice(
                dnsProtocol: proto, host: "dns.example", url: proto == .https ? "https://dns.example/dns-query" : "", bootstrapAddress: "192.0.2.10")
            guard case .explicit(let primary, _) = try DNSProxySettings(appSettings: app).source else { return XCTFail() }
            XCTAssertEqual(primary.host, expectsConnectHost, "\(proto)")
            XCTAssertEqual(primary.bootstrapAddress, proto == .https ? "192.0.2.10" : nil, "\(proto)")
        }
    }

    func testInvalidProfileScopedInputIsRejectedNotDropped() {
        var app = enabled()
        app.exceptions = [DNSException(domain: "ok.example", profileID: "")]
        XCTAssertThrowsError(try DNSProxySettings(appSettings: app)) {
            XCTAssertEqual($0 as? DNSSettingsConversionError, .invalidException("ok.example in profile "))
        }
        app = enabled()
        app.profileResolvers["work"] = DNSProfileResolver(primary: DNSResolverChoice(dnsProtocol: .tls, host: ""))
        XCTAssertThrowsError(try DNSProxySettings(appSettings: app)) {
            guard case .invalidResolver? = $0 as? DNSSettingsConversionError else { return XCTFail("\($0)") }
        }
        app = enabled()
        app.profileResolvers["work"] = DNSProfileResolver(primary: DNSResolverChoice(preset: "Quad9", dnsProtocol: .https))
        app.disabledInProfiles = ["work"]
        XCTAssertThrowsError(try DNSProxySettings(appSettings: app), "a profile cannot both turn encryption off and have its own resolver")
        app = enabled()
        app.profileResolvers[""] = DNSProfileResolver(primary: DNSResolverChoice(preset: "Quad9", dnsProtocol: .https))
        XCTAssertThrowsError(try DNSProxySettings(appSettings: app))
    }
}
