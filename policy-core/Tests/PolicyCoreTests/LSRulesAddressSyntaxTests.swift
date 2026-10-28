import Foundation
import XCTest
@testable import PolicyCore

final class LSRulesAddressSyntaxTests: XCTestCase {
    private func destination(_ text: String) throws -> Destination {
        let result = try LSRulesFixture.importText(LSRulesFixture.file(rule: #""process": "any", "remote-addresses": "\#(text)""#))
        return try XCTUnwrap(result.rules[0].destination)
    }
    private func fails(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(
            LSRulesFixture.issues(LSRulesFixture.file(rule: #""process": "any", "remote-addresses": "\#(text)""#)).isEmpty, text, file: file, line: line)
    }

    func testSingleAddressesAndCanonicalIPv6() throws {
        var d = try destination("203.0.113.5")
        XCTAssertEqual(d.kind, .ip)
        XCTAssertEqual(d.value, "203.0.113.5")
        XCTAssertNil(d.values)
        d = try destination("2001:0DB8:0:0:0:0:0:1")
        XCTAssertEqual(d.value, "2001:db8::1")
        d = try destination("::1")
        XCTAssertEqual(d.value, "::1")
        d = try destination("::ffff:192.0.2.1")
        XCTAssertEqual(d.value, "192.0.2.1", "an IPv4-mapped address is the IPv4 address it carries (BUG-CORE-05)")
        d = try destination(" 10.0.0.1 ")
        XCTAssertEqual(d.value, "10.0.0.1")
    }

    func testRangesCidrAndMerging() throws {
        var d = try destination("10.0.0.1-10.0.0.9")
        XCTAssertNil(d.value)
        XCTAssertEqual(d.values, ["10.0.0.1-10.0.0.9"])
        d = try destination("10.0.0.5-10.0.0.5")
        XCTAssertEqual(d.value, "10.0.0.5", "a one-address range is a single address")
        d = try destination("10.0.0.0/24 , 10.0.1.0/24")
        XCTAssertEqual(d.values, ["10.0.0.0-10.0.1.255"], "adjacent blocks merge")
        d = try destination("192.168.1.77/24")
        XCTAssertEqual(d.values, ["192.168.1.0-192.168.1.255"], "host bits are masked")
        d = try destination("0.0.0.0/0")
        XCTAssertEqual(d.values, ["0.0.0.0-255.255.255.255"])
        d = try destination("203.0.113.9/32")
        XCTAssertEqual(d.value, "203.0.113.9")
        d = try destination("2001:db8::/32")
        XCTAssertEqual(d.values, ["2001:db8::-2001:db8:ffff:ffff:ffff:ffff:ffff:ffff"])
        d = try destination("::/0")
        XCTAssertEqual(d.values, ["::-ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff"])
        d = try destination("fe80::1-fe80::ff")
        XCTAssertEqual(d.values, ["fe80::1-fe80::ff"])
        d = try destination("10.0.0.9-10.0.0.1, 1.1.1.1".replacingOccurrences(of: "10.0.0.9-10.0.0.1", with: "10.0.0.1-10.0.0.9"))
        XCTAssertEqual(d.values, ["1.1.1.1", "10.0.0.1-10.0.0.9"])
        d = try destination("2001:db8::1, 192.0.2.1, 2001:db8::1")
        XCTAssertEqual(d.values, ["192.0.2.1", "2001:db8::1"], "IPv4 first, repeats merged")
        d = try destination("1.1.1.1-1.1.1.5, 1.1.1.3-1.1.1.9, 1.1.1.10")
        XCTAssertEqual(d.values, ["1.1.1.1-1.1.1.10"], "overlapping and adjacent ranges merge")
        // CIDR and the equivalent range give the same destination.
        let viaCIDR = try destination("172.16.0.0/12")
        let viaRange = try destination("172.16.0.0-172.31.255.255")
        XCTAssertEqual(LSRulesFixture.canonical(viaCIDR), LSRulesFixture.canonical(viaRange))
        // CIDR is an extension: it is accepted, and said so.
        let cidr = try LSRulesFixture.importText(LSRulesFixture.file(rule: #""process": "any", "remote-addresses": "172.16.0.0/12""#))
        XCTAssertTrue(cidr.report.findings.contains { $0.kind == .extensionSyntax })
        XCTAssertFalse(cidr.report.hasLoss)
        let plain = try LSRulesFixture.importText(LSRulesFixture.file(rule: #""process": "any", "remote-addresses": "172.16.0.0-172.31.255.255""#))
        XCTAssertFalse(plain.report.findings.contains { $0.kind == .extensionSyntax })
    }

    func testMalformedAddresses() {
        for bad in [
            "", " ", ",", "1.1.1.1,", ",1.1.1.1", "1.1.1.1,,2.2.2.2", "1.2.3", "1.2.3.4.5", "256.1.1.1", "1.1.1.1-", "-1.1.1.1", "1.1.1.1-2.2.2",
            "1.1.1.9-1.1.1.1", "1.1.1.1-::2", "::2-1.1.1.1",
            "1.1.1.1-2.2.2.2-3.3.3.3", "1.2.3.4/", "1.2.3.4/33", "::/129", "1.2.3.4/-1", "1.2.3.4/+8", "1.2.3.4/8/8", "/8", "1.2.3.4/x", "fe80::1%en0", "[::1]",
            ":::", "1::2::3", "localhost", "example.com", "any", "１.１.１.１", "1.1.1.1/٣", "0x7f.0.0.1", "1.1.1.1 2.2.2.2", "2001:db8::g"
        ] {
            fails(bad)
        }
    }

    func testAddressRulesMatchFlowsThroughTheEngine() throws {
        let rule = try LSRulesFixture.importText(
            LSRulesFixture.file(rule: #""process": "any", "remote-addresses": "10.0.0.0/8, 2001:db8::/32, 192.0.2.7-192.0.2.9", "action": "deny""#))
        var engine = try PolicyEngine(policy: Policy(rules: rule.rules, groups: [rule.group]))
        for address in ["10.255.255.255", "10.0.0.0", "2001:db8::1", "2001:db8:ffff::1", "192.0.2.7", "192.0.2.9"] {
            XCTAssertEqual(engine.evaluate(LSRulesFixture.flow(address)).action, .deny, address)
        }
        for address in ["11.0.0.0", "9.255.255.255", "2001:db9::1", "192.0.2.6", "192.0.2.10", "::1"] {
            XCTAssertEqual(engine.evaluate(LSRulesFixture.flow(address)).action, .ask, address)
        }
    }

    func testSmallerRangeOutranksLargerRangeAndSingleAddressOutranksRange() throws {
        func rule(_ addresses: String, _ action: String) throws -> LSRulesImportResult {
            try LSRulesFixture.importText(
                #"{"rules": [{"process": "any", "remote-addresses": "\#(addresses)", "action": "\#(action)"}]}"#, LSRulesFixture.options("g-\(action)"))
        }
        let wide = try rule("10.0.0.0-10.0.255.255", "deny")
        let narrow = try rule("10.0.1.0-10.0.1.255", "allow")
        let single = try rule("10.0.1.5", "deny")
        var groups = [wide.group, narrow.group, single.group]
        groups[2].id = "g-deny"
        XCTAssertEqual(single.group.id, "g-deny")
        var policy = Policy(rules: wide.rules + narrow.rules, groups: [wide.group, narrow.group])
        var engine = try PolicyEngine(policy: policy)
        XCTAssertEqual(engine.evaluate(LSRulesFixture.flow("10.0.1.9")).action, .allow, "smaller range wins")
        XCTAssertEqual(engine.evaluate(LSRulesFixture.flow("10.0.2.9")).action, .deny)
        var more = single.rules[0]
        more.groupID = "g-allow"
        policy.rules.append(more)
        engine = try PolicyEngine(policy: policy)
        XCTAssertEqual(engine.evaluate(LSRulesFixture.flow("10.0.1.5")).action, .deny, "one address beats a range")
    }
}
