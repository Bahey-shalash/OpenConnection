import Foundation
import Testing
@testable import OpenConnectionKit

/// DNS blocking (Pi-hole on the Mac) is on unless switched off, and travels to the service as `settings.dns.dnsBlocking`.
extension DNSSettingsTests {
    @Test("DNS blocking defaults on and is encoded under dns")
    func dnsBlockingDefaultsOnAndIsEncodedUnderDNS() throws {
        #expect(try JSONDecoder().decode(DNSSettings.self, from: Data("{}".utf8)).dnsBlocking)
        var dns = DNSSettings()
        dns.dnsBlocking = false
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(dns)) as? [String: Any]
        #expect(object?["dnsBlocking"] as? Bool == false)
        #expect(!(try JSONDecoder().decode(DNSSettings.self, from: JSONEncoder().encode(dns)).dnsBlocking))
    }
}
