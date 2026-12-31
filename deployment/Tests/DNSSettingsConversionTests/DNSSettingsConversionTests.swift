import DNSResolver
import Foundation
import OpenConnectionKit
import Testing

@testable import DNSProxyCore
@testable import DNSSettingsConversion

struct DNSSettingsConversionTests {
    private func enabled() -> DNSSettings {
        var settings = DNSSettings()
        settings.enabled = true
        return settings
    }

    private func isInvalidResolver(_ error: DNSSettingsConversionError?) -> Bool {
        if case .invalidResolver? = error { return true }
        return false
    }

    /// Encryption off still runs the proxy for name attribution, but only towards the system's resolvers. Exceptions and per-profile
    /// resolvers the user kept for when encryption is on are not applied.
    @Test("with encryption off the proxy attributes names through the system resolvers only")
    func encryptionOffAttributesNamesThroughTheSystemResolversOnly() throws {
        var app = DNSSettings()
        try app.addException(domain: "lab.example", plainServer: "192.0.2.53")
        app.disabledInProfiles = ["travel"]
        let settings = try DNSProxySettings(appSettings: app, activeProfile: "travel")
        #expect(settings.source == .system)
        #expect(settings.recordAttribution)
        #expect(settings.exceptions.isEmpty)
        #expect(settings.profiles.isEmpty)
        #expect(settings.activeProfile == "travel")
        #expect(settings.routingTable.decide(name: DNSDomain("www.example.com")!, activeProfile: nil).target == .system)
        #expect(settings.routingTable.decide(name: DNSDomain("www.lab.example")!, activeProfile: nil).target == .system)
    }

    @Test("exceptions become all-profile rules with an optional plain server")
    func exceptionsBecomeAllProfileRulesWithOptionalPlainServer() throws {
        var app = enabled()
        try app.addException(domain: "Corp.Example")
        try app.addException(domain: "lab.example", plainServer: "192.0.2.53")
        let settings = try DNSProxySettings(appSettings: app)
        #expect(settings.exceptions.map { $0.domain.description } == ["corp.example", "lab.example"])
        #expect(settings.exceptions[0].server == nil, "blank server means the system resolver")
        let labServer = try ResolverEndpoint(kind: .udp, host: "192.0.2.53")
        #expect(settings.exceptions[1].server == labServer)
        #expect(settings.exceptions.allSatisfy { $0.profile == nil })
        guard case .explicit = settings.source else {
            Issue.record("expected explicit resolvers")
            return
        }
        #expect(settings.activeProfile == nil)
        #expect(settings.profiles.isEmpty)
    }

    @Test("a profile that disables encryption and the active profile are carried")
    func disableInProfileAndActiveProfileAreCarried() throws {
        var app = enabled()
        app.disabledInProfiles = ["travel", "cafe"]
        let settings = try DNSProxySettings(appSettings: app, activeProfile: "travel")
        #expect(settings.profiles == ["travel": .encryptionOff, "cafe": .encryptionOff])
        #expect(settings.activeProfile == "travel")
        #expect(settings.routingTable.decide(name: DNSDomain("www.example.com")!, activeProfile: settings.activeProfile).target == .system)
        #expect(settings.routingTable.decide(name: DNSDomain("www.example.com")!, activeProfile: "home").reason == .base)
    }

    @Test("an invalid exception or profile is rejected, not dropped")
    func invalidExceptionOrProfileIsRejectedNotDropped() {
        var app = enabled()
        app.exceptions = [DNSException(domain: "bad domain")]
        #expect(throws: DNSSettingsConversionError.invalidException("bad domain")) { try DNSProxySettings(appSettings: app) }
        app = enabled()
        app.exceptions = [DNSException(domain: "ok.example", plainServer: "dns.example")]
        #expect(throws: (any Error).self) { try DNSProxySettings(appSettings: app) }
        app = enabled()
        app.disabledInProfiles = [""]
        #expect(throws: (any Error).self) { try DNSProxySettings(appSettings: app) }
    }

    @Test("a DoH preset keeps the URL host and carries the bootstrap address")
    func dohPresetKeepsTheURLHostAndCarriesTheBootstrapAddress() throws {
        var app = enabled()
        app.primary = DNSResolverChoice(preset: "Quad9", dnsProtocol: .https)
        app.secondary = nil
        guard case .explicit(let primary, _) = try DNSProxySettings(appSettings: app).source else {
            Issue.record("expected explicit resolvers")
            return
        }
        #expect(primary.kind == .https)
        #expect(primary.host == "dns.quad9.net")
        #expect(primary.url?.absoluteString == "https://dns.quad9.net/dns-query")
        #expect(primary.bootstrapAddress == "9.9.9.9", "the preset's published address is used, so the first lookup needs no DNS")
    }

    @Test("a DoT preset connects to the bootstrap address and authenticates the name")
    func dotPresetConnectsToTheBootstrapAddressAndAuthenticatesTheName() throws {
        var app = enabled()
        app.primary = DNSResolverChoice(preset: "Quad9", dnsProtocol: .tls)
        app.secondary = nil
        guard case .explicit(let primary, _) = try DNSProxySettings(appSettings: app).source else {
            Issue.record("expected explicit resolvers")
            return
        }
        #expect(primary.host == "9.9.9.9")
        #expect(primary.serverName == "dns.quad9.net")
        #expect(primary.bootstrapAddress == nil)
    }

    @Test("a custom DoH resolver with a pin and a bootstrap address survives the property list round trip")
    func customDoHWithPinAndUserBootstrapSurvivesThePropertyListRoundTrip() throws {
        var app = enabled()
        let pin = Data(repeating: 0x5a, count: 32)
        app.primary = DNSResolverChoice(
            dnsProtocol: .https, host: "doh.corp.example", port: 8443, spkiBase64: pin.base64EncodedString(), url: "https://doh.corp.example:8443/dns-query",
            bootstrapAddress: "192.0.2.44")
        app.secondary = nil
        try app.addException(domain: "corp.example", plainServer: "192.0.2.53")
        app.disabledInProfiles = ["travel"]
        let settings = try DNSProxySettings(appSettings: app, activeProfile: "work")
        guard case .explicit(let primary, _) = settings.source else {
            Issue.record("expected explicit resolvers")
            return
        }
        #expect(primary.bootstrapAddress == "192.0.2.44")
        #expect(primary.spkiSHA256 == pin)
        #expect(primary.port == 8443)
        let data = try PropertyListSerialization.data(fromPropertyList: settings.providerConfiguration(), format: .binary, options: 0)
        let decoded = try DNSProxySettings(options: PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        #expect(decoded == settings)
    }

    @Test("an exception keeps its scope per profile")
    func exceptionScopeIsKeptPerProfile() throws {
        var app = enabled()
        try app.addException(domain: "corp.example", plainServer: "192.0.2.53")
        try app.addException(domain: "corp.example", plainServer: "192.0.2.99", profileID: "work")
        try app.addException(domain: "lab.example", profileID: "home")
        let settings = try DNSProxySettings(appSettings: app, activeProfile: "work")
        #expect(settings.exceptions.map(\.profile) == [nil, "work", "home"])
        let name = DNSDomain("www.corp.example")!
        let inWork = settings.routingTable.decide(name: name, activeProfile: "work")
        let workServer = try ResolverEndpoint(kind: .udp, host: "192.0.2.99")
        #expect(inWork.target == .plain(workServer), "the work-specific exception beats the all-profiles one")
        let inHome = settings.routingTable.decide(name: name, activeProfile: "home")
        let allProfilesServer = try ResolverEndpoint(kind: .udp, host: "192.0.2.53")
        #expect(inHome.target == .plain(allProfilesServer))
        let labElsewhere = settings.routingTable.decide(name: DNSDomain("a.lab.example")!, activeProfile: "work")
        #expect(labElsewhere.reason == .base, "an exception scoped to another profile does not apply")
    }

    @Test("profile resolvers become per-profile overrides with their bootstrap address")
    func profileResolversBecomePerProfileOverridesWithBootstrap() throws {
        var app = enabled()
        app.profileResolvers["work"] = DNSProfileResolver(
            primary: DNSResolverChoice(preset: "Cloudflare", dnsProtocol: .https),
            secondary: DNSResolverChoice(dnsProtocol: .tls, host: "dot.corp.example", bootstrapAddress: "192.0.2.77"))
        app.disabledInProfiles = ["cafe"]
        let settings = try DNSProxySettings(appSettings: app, activeProfile: "work")
        guard case .resolver(let primary, let secondary)? = settings.profiles["work"] else {
            Issue.record("expected a resolver override")
            return
        }
        #expect(primary.kind == .https)
        #expect(primary.host == "cloudflare-dns.com")
        #expect(primary.bootstrapAddress == "1.1.1.1")
        #expect(secondary?.kind == .tls)
        #expect(secondary?.host == "192.0.2.77")
        #expect(secondary?.serverName == "dot.corp.example")
        #expect(settings.profiles["cafe"] == .encryptionOff)
        // Routing: the work profile's own resolver, the base elsewhere, nothing encrypted in the cafe.
        let name = DNSDomain("www.example.com")!
        if case .encrypted(let routed, _) = settings.routingTable.decide(name: name, activeProfile: "work").target {
            #expect(routed.host == "cloudflare-dns.com")
        } else {
            Issue.record("expected an encrypted target in the work profile")
        }
        #expect(settings.routingTable.decide(name: name, activeProfile: "cafe").target == .system)
        #expect(settings.routingTable.decide(name: name, activeProfile: "home").reason == .base)
        // And it survives the property list the OS hands the extension.
        let data = try PropertyListSerialization.data(fromPropertyList: settings.providerConfiguration(), format: .binary, options: 0)
        #expect(try DNSProxySettings(options: PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]) == settings)
    }

    @Test(
        "a bootstrap address is carried for every encrypted protocol, DoH included",
        arguments: [(DNSProtocolChoice.https, "dns.example"), (.tls, "192.0.2.10"), (.quic, "192.0.2.10")])
    func bootstrapIsCarriedForEveryEncryptedProtocol(proto: DNSProtocolChoice, expectsConnectHost: String) throws {
        var app = enabled()
        app.secondary = nil
        app.primary = DNSResolverChoice(
            dnsProtocol: proto, host: "dns.example", url: proto == .https ? "https://dns.example/dns-query" : "", bootstrapAddress: "192.0.2.10")
        guard case .explicit(let primary, _) = try DNSProxySettings(appSettings: app).source else {
            Issue.record("expected explicit resolvers")
            return
        }
        #expect(primary.host == expectsConnectHost, "\(proto)")
        #expect(primary.bootstrapAddress == (proto == .https ? "192.0.2.10" : nil), "\(proto)")
    }

    @Test("invalid profile-scoped input is rejected, not dropped")
    func invalidProfileScopedInputIsRejectedNotDropped() {
        var app = enabled()
        app.exceptions = [DNSException(domain: "ok.example", profileID: "")]
        #expect(throws: DNSSettingsConversionError.invalidException("ok.example in profile ")) { try DNSProxySettings(appSettings: app) }
        app = enabled()
        app.profileResolvers["work"] = DNSProfileResolver(primary: DNSResolverChoice(dnsProtocol: .tls, host: ""))
        let resolverError = #expect(throws: DNSSettingsConversionError.self) { try DNSProxySettings(appSettings: app) }
        #expect(isInvalidResolver(resolverError), "\(String(describing: resolverError))")
        app = enabled()
        app.profileResolvers["work"] = DNSProfileResolver(primary: DNSResolverChoice(preset: "Quad9", dnsProtocol: .https))
        app.disabledInProfiles = ["work"]
        #expect(throws: (any Error).self, "a profile cannot both turn encryption off and have its own resolver") {
            try DNSProxySettings(appSettings: app)
        }
        app = enabled()
        app.profileResolvers[""] = DNSProfileResolver(primary: DNSResolverChoice(preset: "Quad9", dnsProtocol: .https))
        #expect(throws: (any Error).self) { try DNSProxySettings(appSettings: app) }
    }

    @Test("an address with a port above 65535 is refused, not a crash")
    func portAboveTheRangeIsRefused() {
        var app = enabled()
        app.primary = DNSResolverChoice(dnsProtocol: .https, host: "dns.example", url: "https://dns.example:70000/dns-query")
        let error = #expect(throws: DNSSettingsConversionError.self) { try DNSProxySettings(appSettings: app) }
        #expect(isInvalidResolver(error))
    }

    /// For a server of one's own only: a public one takes no pin, and what its stored choice still holds is not read.
    @Test("a pin that cannot be read is refused, never dropped")
    func unreadablePinIsRefused() {
        var app = enabled()
        app.primary = DNSResolverChoice(dnsProtocol: .tls, host: "dot.corp.example", spkiBase64: "not base64!")
        let error = #expect(throws: DNSSettingsConversionError.self) { try DNSProxySettings(appSettings: app) }
        #expect(isInvalidResolver(error))
    }

    @Test("a server without encryption is refused as first, backup and profile server", arguments: [DNSProtocolChoice.udp, .tcp])
    func aPlainServerIsRefused(proto: DNSProtocolChoice) throws {
        let plain = DNSResolverChoice(dnsProtocol: proto, host: "192.0.2.1")
        let encrypted = DNSResolverChoice(preset: "Quad9", dnsProtocol: .https)
        let changes: [(inout DNSSettings) -> Void] = [
            { $0.primary = plain }, { $0.secondary = plain }, { $0.profileResolvers["work"] = DNSProfileResolver(primary: plain) },
            { $0.profileResolvers["work"] = DNSProfileResolver(primary: encrypted, secondary: plain) }
        ]
        for change in changes {
            var app = enabled()
            change(&app)
            #expect(throws: DNSSettingsConversionError.invalidResolver("192.0.2.1")) { try DNSProxySettings(appSettings: app) }
            app.enabled = false
            #expect(try DNSProxySettings(appSettings: app).source == .system, "with encryption off it is not used")
        }
    }

    /// The proxy refused them, kept the settings it had and nobody was told.
    @Test("settings the proxy would refuse are refused here")
    func settingsTheProxyWouldRefuseAreRefusedHere() throws {
        var twice = enabled()
        twice.exceptions = [DNSException(domain: "corp.example"), DNSException(domain: "Corp.example.")]
        #expect(throws: DNSSettingsConversionError.invalidException("Corp.example.")) { try DNSProxySettings(appSettings: twice) }
        var many = enabled()
        many.exceptions = (0...DNSSettings.maximumExceptions).map { DNSException(domain: "d\($0).example") }
        #expect(throws: DNSProxySettingsError.self) { try DNSProxySettings(appSettings: many) }
        #expect(!many.problems().isEmpty, "and the page has words for it")
    }

    /// A stored choice can still hold what was typed for a server of one's own: no control shows it while a public one is chosen.
    @Test("a public server is used as published, whatever else the stored choice still holds")
    func aPublicServerIgnoresWhatWasTypedForAnother() throws {
        for kind in [DNSProtocolChoice.https, .tls, .quic] {
            var app = enabled()
            app.primary = DNSResolverChoice()
            app.primary.preset = "Quad9"
            app.primary.dnsProtocol = kind
            let published = try DNSProxySettings(appSettings: app)
            app.primary.port = 8853
            app.primary.spkiBase64 = Data(repeating: 7, count: 32).base64EncodedString()
            app.primary.bootstrapAddress = "192.0.2.77"
            #expect(try DNSProxySettings(appSettings: app).source == published.source, "\(kind)")
        }
    }
}
