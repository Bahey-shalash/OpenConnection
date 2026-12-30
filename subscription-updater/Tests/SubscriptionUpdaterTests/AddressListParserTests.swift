import Foundation
import PolicyCore
import Testing

@testable import SubscriptionUpdater

/// The IP and CIDR list format: entries, ranges, refusals, and the rules that match flows.
struct AddressListParserTests {
    private func data(_ s: String) -> Data { Data(s.utf8) }

    @Test("mixed families, ranges and CIDR are read and counted")
    func mixedFamiliesRangesAndCIDR() throws {
        let list = """
            # blocklist of addresses
            203.0.113.7
            198.51.100.0/24   # inline comment
            192.0.2.10 - 192.0.2.20
            2001:db8::1
            2001:db8:abcd::/48
            2001:DB8::10-2001:db8::20
            10.1.2.3/8
            203.0.113.7
            ; semicolon comment
            """
        let r = try AddressListParser.parse(data(list))
        #expect(
            r.entries.map(\.text)
                == ["203.0.113.7", "198.51.100.0/24", "192.0.2.10-192.0.2.20", "2001:db8::1", "2001:db8:abcd::/48", "2001:db8::10-2001:db8::20", "10.0.0.0/8"])
        #expect(r.entries.map(\.kind) == [.address, .cidr, .range, .address, .cidr, .range, .cidr])
        #expect(r.ipv4Count == 4)
        #expect(r.ipv6Count == 3)
        #expect(r.duplicateCount == 1)
        #expect(r.commentCount == 2)
        #expect(r.rejectedLineNumbers.isEmpty)
    }

    @Test("malformed lines are rejected by number")
    func malformedLinesRejectedByNumber() throws {
        let list = """
            1.2.3.4
            999.1.1.1
            1.2.3.4/33
            2001:db8::/129
            1.2.3.4-2001:db8::1
            1.2.3.9-1.2.3.1
            example.com
            1.2.3
            fe80::1%en0
            1.2.3.4/
            1.2.3.4/x
            01.2.3.4/8/9
            5.6.7.8
            """
        let r = try AddressListParser.parse(data(list))
        #expect(r.entries.map(\.text) == ["1.2.3.4", "5.6.7.8"])
        #expect(r.rejectedLineNumbers == Array(2...12))
    }

    @Test("the whole address space is refused")
    func refusesWholeAddressSpace() throws {
        let r = try AddressListParser.parse(data("0.0.0.0/0\n::/0\n0.0.0.0-255.255.255.255\n::-ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff\n1.1.1.1\n"))
        #expect(r.entries.map(\.text) == ["1.1.1.1"])
        #expect(r.wholeSpaceEntryCount == 4)
    }

    /// `::ffff:0:0/96` is the whole IPv4 space to PolicyCore, and two halves are as good as the whole.
    @Test("an entry that takes too much of an address space is refused, however it is written")
    func refusesTooWideEntries() throws {
        let refused = ["::ffff:0:0/96", "::ffff:0.0.0.0-::ffff:255.255.255.255", "0.0.0.0/1", "128.0.0.0/1", "0.0.0.1-255.255.255.255", "2000::/3"]
        let kept = ["10.0.0.0/8", "fc00::/7", "fe80::/10", "2400::/12"]
        let r = try AddressListParser.parse(data((refused + kept).joined(separator: "\n")))
        #expect(r.entries.map(\.text) == kept)
        #expect(r.wholeSpaceEntryCount == refused.count)
        #expect(r.rejectedLineNumbers == Array(1...refused.count))
    }

    @Test("a single-element range becomes an address")
    func singleElementRangeBecomesAddress() throws {
        let r = try AddressListParser.parse(data("9.9.9.9-9.9.9.9\n"))
        #expect(r.entries == [AddressListEntry(kind: .address, text: "9.9.9.9", isIPv6: false)])
    }

    @Test("the rules are accepted by PolicyCore and match")
    func rulesAreAcceptedByPolicyCoreAndMatch() throws {
        let r = try AddressListParser.parse(
            data("203.0.113.7\n198.51.100.0/24\n192.0.2.10-192.0.2.20\n2001:db8::1\n2001:db8:abcd::/48\n2001:db8::10-2001:db8::20\n"))
        let rules = AddressListParser.rules(from: r, groupID: "ips")
        #expect(rules.count == 6)
        #expect(rules.allSatisfy { $0.action == .deny && $0.groupID == "ips" })
        let engineBase = try PolicyEngine(policy: Policy(rules: rules, groups: [RuleGroup(id: "ips", enabled: true, isBlocklist: true)]))
        func action(_ address: String) -> Action {
            var e = engineBase
            return e.evaluate(
                Flow(
                    id: "f", process: ProcessIdentity(path: "/app", codeIdentifier: "x"), userID: 501, direction: .outgoing, transport: .tcp,
                    remoteAddress: address, remotePort: 443, timestamp: Date(timeIntervalSince1970: 1_800_000_000))
            ).action
        }
        #expect(action("203.0.113.7") == .deny)
        #expect(action("198.51.100.200") == .deny)
        #expect(action("192.0.2.15") == .deny)
        #expect(action("2001:db8::1") == .deny)
        #expect(action("2001:db8:abcd:1::5") == .deny)
        #expect(action("2001:db8::18") == .deny)
        #expect(action("192.0.2.21") != .deny)
        #expect(action("203.0.113.8") != .deny)
        #expect(action("2001:db8::21") != .deny)
    }

    /// Pins invariants.md D14: the address list recipe uses kind `address` for every entry kind.
    @Test("rule IDs use the address recipe for every entry kind")
    func ruleIDsUseTheAddressRecipe() throws {
        let parsed = try AddressListParser.parse(Data("203.0.113.9\n198.51.100.0/24\n".utf8))
        let rules = AddressListParser.rules(from: parsed, groupID: "g1")
        #expect(Set(rules.map(\.id)) == ["b-c7ogNjIB-0VCa", "b-CTmOeAnxtCDay"])
    }
}
