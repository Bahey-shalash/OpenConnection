import Foundation
import Testing
@testable import PolicyCore

struct IPAddressSyntaxTests {
    @Test("an IPv4 or IPv6 address is valid", arguments: ["1.2.3.4", "::1", "2001:db8::1", "::ffff:1.2.3.4"])
    func ipv4OrIPv6AddressIsValid(address: String) {
        #expect(IPAddressSyntax.isValid(address))
    }

    @Test("anything else is invalid", arguments: ["", "1.2.3", "1.2.3.4/8", "example.com", "1.2.3.4 ", "256.1.1.1"])
    func anythingElseIsInvalid(text: String) {
        #expect(!IPAddressSyntax.isValid(text))
    }
}
