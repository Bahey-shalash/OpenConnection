import Foundation
import Testing
@testable import PolicyCore

/// How wide an address entry of a blocklist may be.
struct BlocklistAddressLimitTests {
    @Test(
        "an entry that takes a whole address space or a large part of it is over the limit, however it is written",
        arguments: [
            "0.0.0.0/0", "::/0", "0.0.0.0/1", "128.0.0.0/1", "8.0.0.0/7", "0.0.0.0-255.255.255.255", "1.0.0.0-255.255.255.254", "9.255.255.255-10.255.255.255",
            // The same IPv4 space as IPv4-mapped IPv6 addresses.
            "::ffff:0:0/96", "::ffff:0.0.0.0/96", "::ffff:128.0.0.0/97", "::ffff:0.0.0.0-::ffff:255.255.255.255",
            // Every public IPv6 address, and the half of the space with none.
            "2000::/3", "8000::/1", "fc00::/6", "::-ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff", "2000::-3fff:ffff::"
        ])
    func tooWideEntryIsOverTheLimit(entry: String) throws {
        #expect(try BlocklistAddressLimit.isExceeded(by: entry))
    }

    @Test(
        "the blocks real lists hold are within the limit",
        arguments: [
            "1.2.3.4", "10.0.0.0/8", "0.0.0.0/8", "11.0.0.0-11.255.255.255", "9.255.255.255-10.255.255.254", "198.51.100.0/24", "::ffff:10.0.0.0/104",
            "2001:db8::1", "fc00::/7", "fe80::/10", "ff00::/8", "2400::/12", "2001:db8::-2001:db8:ffff::"
        ])
    func blocksOfRealListsAreWithinTheLimit(entry: String) throws {
        #expect(try !BlocklistAddressLimit.isExceeded(by: entry))
    }

    @Test("text that is no address, range or block throws", arguments: ["", "example.com", "1.2.3.4/33", "::-::ffff:1.2.3.4"])
    func otherTextThrows(text: String) {
        #expect(throws: PolicyError.self) { try BlocklistAddressLimit.isExceeded(by: text) }
    }
}
