import XCTest
@testable import OpenConnectionKit

@MainActor final class SettingsTests: XCTestCase {
    func testSettingsCodableRoundTrip() throws {
        var s = AppSettings()
        s.alert.timeoutEnabled = true
        s.alert.defaultLifetime = .forever
        s.controlCenter.rateUnit = .bits
        s.dns.enabled = true
        s.monitor.additionalLocalRanges = ["10.8.0.0/16"]
        s.update.lastChecked = Date(timeIntervalSince1970: 1_800_000_000)
        try s.dns.addException(domain: "Corp.Example.com", plainServer: "192.0.2.53")
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        XCTAssertEqual(try d.decode(AppSettings.self, from: e.encode(s)), s)
    }
    func testAdditionalRangeValidation() {
        // What the engine accepts for an additional local range, including an inclusive range of addresses (`LocalNetwork.isValidRange`).
        for ok in ["10.0.0.0/8", "192.168.1.5", "fd00::/8", "::1", "10.0.0.1 - 10.0.0.9"] { XCTAssertTrue(AppSettings.validRange(ok), ok) }
        let bad = ["", "10.0.0.0/33", "abc", "10.0.0/8", "fd00::/129", "1.2.3.4/x", "1.2.3.4/", "10.0.0.9-10.0.0.1"]
        for text in bad { XCTAssertFalse(AppSettings.validRange(text), text) }
    }
    func testDNSResolverValidation() {
        XCTAssertTrue(DNSResolverChoice(preset: "Quad9", dnsProtocol: .https).validate().isEmpty)
        XCTAssertFalse(DNSResolverChoice(preset: "Google", dnsProtocol: .quic).validate().isEmpty)
        XCTAssertFalse(DNSResolverChoice(dnsProtocol: .tls, host: "").validate().isEmpty)
        XCTAssertTrue(
            DNSResolverChoice(dnsProtocol: .tls, host: "dns.example.net", port: 853, spkiBase64: Data(repeating: 1, count: 32).base64EncodedString()).validate()
                .isEmpty)
        XCTAssertFalse(DNSResolverChoice(dnsProtocol: .tls, host: "dns.example.net", spkiBase64: "not base64!!").validate().isEmpty)
        XCTAssertFalse(
            DNSResolverChoice(dnsProtocol: .tls, host: "dns.example.net", spkiBase64: Data(repeating: 1, count: 16).base64EncodedString()).validate().isEmpty)
        XCTAssertFalse(DNSResolverChoice(dnsProtocol: .https, host: "dns.example.net", url: "http://dns.example.net/q").validate().isEmpty)
        XCTAssertTrue(DNSResolverChoice(dnsProtocol: .https, host: "dns.example.net", url: "https://dns.example.net/dns-query").validate().isEmpty)
        XCTAssertFalse(
            DNSResolverChoice(dnsProtocol: .udp, host: "192.0.2.1", spkiBase64: Data(repeating: 1, count: 32).base64EncodedString()).validate().isEmpty)
        XCTAssertFalse(DNSResolverChoice(dnsProtocol: .tcp, host: "bad host").validate().isEmpty)
    }
    func testDNSExceptionsAndEncryptionState() throws {
        var dns = DNSSettings()
        XCTAssertThrowsError(try dns.addException(domain: "bad domain!"))
        XCTAssertThrowsError(try dns.addException(domain: "a.example.com", plainServer: "nope"))
        try dns.addException(domain: "a.example.com")
        XCTAssertThrowsError(try dns.addException(domain: "A.example.com"))
        XCTAssertFalse(dns.isEncrypting(activeProfileID: nil))
        dns.enabled = true
        XCTAssertTrue(dns.isEncrypting(activeProfileID: nil))
        dns.disabledInProfiles = ["travel"]
        XCTAssertFalse(dns.isEncrypting(activeProfileID: "travel"))
        XCTAssertTrue(dns.isEncrypting(activeProfileID: "home"))
        dns.primary = DNSResolverChoice()
        XCTAssertFalse(dns.isEncrypting(activeProfileID: nil), "an incomplete resolver never claims encryption")
    }
    func testSettingsDriveAppState() throws {
        let model = AppGraph.testing()
        model.controls.operationMode = .silentAllow
        XCTAssertEqual(model.store.mode, .silentAllow)
        model.controls.filterEnabled = false
        XCTAssertFalse(model.store.settings.general.filterEnabled)
        XCTAssertEqual(model.alerts.context.settings().timeoutSeconds, 30)
        model.store.settings.alert.timeoutSeconds = 45
        XCTAssertEqual(model.alerts.context.settings().timeoutSeconds, 45)
        model.store.settings.monitor.range = .day
        XCTAssertEqual(model.monitor.range, .day)
        model.monitor.hierarchy = .domain
        XCTAssertEqual(model.store.settings.monitor.hierarchy, .domain)
        model.store.settings.security.allowRuleEditing = false
        XCTAssertTrue(model.store.editingLocked)
    }
    func testDNSTestUsesInjectedCollaborator() async {
        let model = AppGraph.testing()
        await model.dnsTest.run()
        XCTAssertEqual(model.dnsTest.result?.encrypted, false)
        await model.updates.check(force: true)
        XCTAssertTrue(model.updates.statusText?.contains("No update feed is configured") == true)
        XCTAssertFalse(model.updates.isConfigured)
    }
}
