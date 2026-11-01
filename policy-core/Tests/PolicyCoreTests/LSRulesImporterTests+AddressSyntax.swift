import Foundation
import Testing
@testable import PolicyCore

/// The `remote-addresses` syntax of `LSRulesImporter`: single addresses, ranges, CIDR blocks, merging and rejection.
extension LSRulesImporterTests {
    private static func destination(_ text: String) throws -> Destination {
        let result = try LSRulesFixture.importText(LSRulesFixture.file(rule: #""process": "any", "remote-addresses": "\#(text)""#))
        return try #require(result.rules[0].destination)
    }

    @Test("a single address becomes an IP destination with one value")
    func singleAddressBecomesAnIPDestinationWithOneValue() throws {
        let d = try Self.destination("203.0.113.5")
        #expect(d.kind == .ip)
        #expect(d.value == "203.0.113.5")
        #expect(d.values == nil)
    }

    @Test(
        "an address is written in its canonical form",
        arguments: [
            ("2001:0DB8:0:0:0:0:0:1", "2001:db8::1"), ("::1", "::1"),
            // An IPv4-mapped address is the IPv4 address it carries (BUG-CORE-05).
            ("::ffff:192.0.2.1", "192.0.2.1"), (" 10.0.0.1 ", "10.0.0.1")
        ])
    func addressIsWrittenInItsCanonicalForm(text: String, value: String) throws {
        #expect(try Self.destination(text).value == value)
    }

    @Test("a range is kept as one value and has no single address")
    func rangeIsKeptAsOneValueAndHasNoSingleAddress() throws {
        let d = try Self.destination("10.0.0.1-10.0.0.9")
        #expect(d.value == nil)
        #expect(d.values == ["10.0.0.1-10.0.0.9"])
    }

    @Test(
        "a one-address range or block is a single address",
        arguments: [("10.0.0.5-10.0.0.5", "10.0.0.5"), ("203.0.113.9/32", "203.0.113.9")])
    func oneAddressRangeOrBlockIsASingleAddress(text: String, value: String) throws {
        #expect(try Self.destination(text).value == value)
    }

    @Test(
        "blocks and ranges are masked, sorted and merged into canonical ranges",
        arguments: [
            // Adjacent blocks merge.
            ("10.0.0.0/24 , 10.0.1.0/24", ["10.0.0.0-10.0.1.255"]),
            // Host bits are masked.
            ("192.168.1.77/24", ["192.168.1.0-192.168.1.255"]), ("0.0.0.0/0", ["0.0.0.0-255.255.255.255"]),
            ("2001:db8::/32", ["2001:db8::-2001:db8:ffff:ffff:ffff:ffff:ffff:ffff"]), ("::/0", ["::-ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff"]),
            ("fe80::1-fe80::ff", ["fe80::1-fe80::ff"]), ("10.0.0.1-10.0.0.9, 1.1.1.1", ["1.1.1.1", "10.0.0.1-10.0.0.9"]),
            // IPv4 first, repeats merged.
            ("2001:db8::1, 192.0.2.1, 2001:db8::1", ["192.0.2.1", "2001:db8::1"]),
            // Overlapping and adjacent ranges merge.
            ("1.1.1.1-1.1.1.5, 1.1.1.3-1.1.1.9, 1.1.1.10", ["1.1.1.1-1.1.1.10"])
        ])
    func blocksAndRangesAreMaskedSortedAndMergedIntoCanonicalRanges(text: String, values: [String]) throws {
        #expect(try Self.destination(text).values == values)
    }

    @Test("a CIDR block and the equivalent range give the same destination")
    func cidrBlockAndTheEquivalentRangeGiveTheSameDestination() throws {
        let viaCIDR = try Self.destination("172.16.0.0/12")
        let viaRange = try Self.destination("172.16.0.0-172.31.255.255")
        #expect(LSRulesFixture.canonical(viaCIDR) == LSRulesFixture.canonical(viaRange))
    }

    @Test("CIDR is an extension: it is accepted, and said so")
    func cidrIsAnExtensionItIsAcceptedAndSaidSo() throws {
        let cidr = try LSRulesFixture.importText(LSRulesFixture.file(rule: #""process": "any", "remote-addresses": "172.16.0.0/12""#))
        #expect(cidr.report.findings.contains { $0.kind == .extensionSyntax })
        #expect(!cidr.report.hasLoss)
        let plain = try LSRulesFixture.importText(LSRulesFixture.file(rule: #""process": "any", "remote-addresses": "172.16.0.0-172.31.255.255""#))
        #expect(!plain.report.findings.contains { $0.kind == .extensionSyntax })
    }

    @Test(
        "a malformed address list is reported",
        arguments: [
            "", " ", ",", "1.1.1.1,", ",1.1.1.1", "1.1.1.1,,2.2.2.2", "1.2.3", "1.2.3.4.5", "256.1.1.1", "1.1.1.1-", "-1.1.1.1", "1.1.1.1-2.2.2",
            "1.1.1.9-1.1.1.1", "1.1.1.1-::2", "::2-1.1.1.1",
            "1.1.1.1-2.2.2.2-3.3.3.3", "1.2.3.4/", "1.2.3.4/33", "::/129", "1.2.3.4/-1", "1.2.3.4/+8", "1.2.3.4/8/8", "/8", "1.2.3.4/x", "fe80::1%en0", "[::1]",
            ":::", "1::2::3", "localhost", "example.com", "any", "１.１.１.１", "1.1.1.1/٣", "0x7f.0.0.1", "1.1.1.1 2.2.2.2", "2001:db8::g"
        ])
    func malformedAddressListIsReported(bad: String) {
        #expect(!LSRulesFixture.issues(LSRulesFixture.file(rule: #""process": "any", "remote-addresses": "\#(bad)""#)).isEmpty)
    }

    @Test(
        "an address in a rule is denied by the engine", arguments: ["10.255.255.255", "10.0.0.0", "2001:db8::1", "2001:db8:ffff::1", "192.0.2.7", "192.0.2.9"])
    func addressInARuleIsDeniedByTheEngine(address: String) throws {
        var engine = try Self.addressEngine()
        #expect(engine.evaluate(LSRulesFixture.flow(address)).action == .deny)
    }

    @Test("an address outside the rule is left to the mode", arguments: ["11.0.0.0", "9.255.255.255", "2001:db9::1", "192.0.2.6", "192.0.2.10", "::1"])
    func addressOutsideTheRuleIsLeftToTheMode(address: String) throws {
        var engine = try Self.addressEngine()
        #expect(engine.evaluate(LSRulesFixture.flow(address)).action == .ask)
    }

    private static func addressEngine() throws -> PolicyEngine {
        let rule = try LSRulesFixture.importText(
            LSRulesFixture.file(rule: #""process": "any", "remote-addresses": "10.0.0.0/8, 2001:db8::/32, 192.0.2.7-192.0.2.9", "action": "deny""#))
        return try PolicyEngine(policy: Policy(rules: rule.rules, groups: [rule.group]))
    }

    @Test("a smaller range outranks a larger range and a single address outranks a range")
    func smallerRangeOutranksALargerRangeAndASingleAddressOutranksARange() throws {
        func rule(_ addresses: String, _ action: String) throws -> LSRulesImportResult {
            try LSRulesFixture.importText(
                #"{"rules": [{"process": "any", "remote-addresses": "\#(addresses)", "action": "\#(action)"}]}"#, LSRulesFixture.options("g-\(action)"))
        }
        let wide = try rule("10.0.0.0-10.0.255.255", "deny")
        let narrow = try rule("10.0.1.0-10.0.1.255", "allow")
        let single = try rule("10.0.1.5", "deny")
        var groups = [wide.group, narrow.group, single.group]
        groups[2].id = "g-deny"
        #expect(single.group.id == "g-deny")
        var policy = Policy(rules: wide.rules + narrow.rules, groups: [wide.group, narrow.group])
        var engine = try PolicyEngine(policy: policy)
        #expect(engine.evaluate(LSRulesFixture.flow("10.0.1.9")).action == .allow, "smaller range wins")
        #expect(engine.evaluate(LSRulesFixture.flow("10.0.2.9")).action == .deny)
        var more = single.rules[0]
        more.groupID = "g-allow"
        policy.rules.append(more)
        engine = try PolicyEngine(policy: policy)
        #expect(engine.evaluate(LSRulesFixture.flow("10.0.1.5")).action == .deny, "one address beats a range")
    }
}
