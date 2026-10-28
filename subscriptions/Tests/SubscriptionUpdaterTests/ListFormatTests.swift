import XCTest
import PolicyCore
@testable import SubscriptionUpdater

final class ListFormatTests: XCTestCase {
    func data(_ s: String) -> Data { Data(s.utf8) }

    // MARK: Adblock

    func testAdblockBasicBlockCommentsHeaderAndCosmetic() throws {
        let list = """
            [Adblock Plus 2.0]
            ! Title: Example
            ||ads.example.com^
            ||tracker.example.net^$important
            example.org##.banner
            ##.sponsored
            example.com#@#.ok
            #?#div:has(.ad)
            ||Mixed.CASE.example^
            """
        let r = try AdblockListParser.parse(data(list))
        XCTAssertEqual(r.domains, ["ads.example.com", "mixed.case.example", "tracker.example.net"])
        XCTAssertEqual(r.cosmeticRuleCount, 4)
        XCTAssertEqual(r.commentCount, 1)
        XCTAssertEqual(r.headerCount, 1)
        XCTAssertEqual(r.unsupportedRuleCount, 0)
        XCTAssertTrue(r.invalidLineNumbers.isEmpty)
    }

    func testAdblockExceptionsRemoveDomainAndSubdomains() throws {
        let list = """
            ||ads.example.com^
            ||a.cdn.example.com^
            ||b.cdn.example.com^
            ||keep.net^
            @@||ads.example.com^
            @@||cdn.example.com^$important
            @@||unrelated.org^
            """
        let r = try AdblockListParser.parse(data(list))
        XCTAssertEqual(r.domains, ["keep.net"])
        XCTAssertEqual(r.domainsRemovedByExceptions, 3)
        XCTAssertEqual(r.exceptionDomains, ["ads.example.com", "cdn.example.com", "unrelated.org"])
        XCTAssertEqual(r.unrepresentableExceptions, 0)
    }

    func testAdblockExceptionBelowBlockedParentIsReportedNotApplied() throws {
        let r = try AdblockListParser.parse(data("||example.com^\n@@||good.example.com^\n"))
        XCTAssertEqual(r.domains, ["example.com"])
        XCTAssertEqual(r.unrepresentableExceptions, 1)
    }

    func testAdblockUnsupportedShapesAreCountedNotParsed() throws {
        let list = """
            ||ok.example.com^
            ||example.com/ads/banner^
            ||ad*.example.com^
            ||example.com:8080^
            ||example.com^$script,third-party
            ||example.com^$domain=a.com
            ||example.com^$badfilter
            ||example.com
            |http://example.com/x
            /ads[0-9]+/
            ||example.com^*/x
            @@||example.com^$script
            google.com
            0.0.0.0 hosts.example.com
            """
        let r = try AdblockListParser.parse(data(list))
        XCTAssertEqual(r.domains, ["ok.example.com"])
        XCTAssertEqual(r.unsupportedRuleCount, 13)
        XCTAssertEqual(r.cosmeticRuleCount, 0)
    }

    func testAdblockElementHidingExceptionOptionCountsAsCosmetic() throws {
        let r = try AdblockListParser.parse(data("||a.example.com^\n@@||a.example.com^$elemhide\n"))
        XCTAssertEqual(r.domains, ["a.example.com"])
        XCTAssertEqual(r.cosmeticRuleCount, 1)
    }

    func testAdblockMalformedDomainsAndOversizedLines() throws {
        let long = "||" + String(repeating: "a", count: 5000) + ".com^"
        let list = "||bad_name.example^\n||-.^\n||1.2.3.4^\n||localhost^\n||com^\n||ok.example^\n\(long)\n||exa mple.com^\n||münchen.example^\n"
        let r = try AdblockListParser.parse(data(list))
        XCTAssertTrue(r.domains.contains("ok.example"))
        XCTAssertTrue(r.domains.contains("xn--mnchen-3ya.example"), "IDN domains are stored as ACE")
        XCTAssertFalse(r.domains.contains("localhost"))
        XCTAssertEqual(r.invalidLineNumbers, [1, 2, 3, 4, 5, 7, 8], "a space stays inside the host text and fails validation")
        XCTAssertEqual(r.unsupportedRuleCount, 0)
    }

    func testAdblockHandlesCRLFBOMDuplicatesAndInvalidUTF8() throws {
        let r = try AdblockListParser.parse(Data([0xEF, 0xBB, 0xBF]) + data("||a.example^\r\n||a.example^\r\n! c\r\n||b.example^\r\n"))
        XCTAssertEqual(r.domains, ["a.example", "b.example"])
        XCTAssertEqual(r.duplicateCount, 1)
        XCTAssertThrowsError(try AdblockListParser.parse(Data([0xFF, 0xFE, 0x41])))
        XCTAssertThrowsError(try AdblockListParser.parse(Data(count: 17 * 1024 * 1024)))
    }

    func testAdblockRulesAreDenyOnlyDomainRulesAcceptedByPolicyCore() throws {
        let r = try AdblockListParser.parse(data("||ads.example.com^\n||t.example.net^\n"))
        let rules = AdblockListParser.rules(from: r, groupID: "g")
        XCTAssertEqual(rules.count, 2)
        XCTAssertTrue(rules.allSatisfy { $0.action == .deny && $0.groupID == "g" && $0.destination?.kind == .domain })
        XCTAssertEqual(Set(rules.map(\.id)).count, 2)
        // Same IDs as the plain-domain list parser would not collide with ours, and are stable across runs.
        XCTAssertEqual(rules.map(\.id), AdblockListParser.rules(from: r, groupID: "g").map(\.id))
        var engine = try PolicyEngine(policy: Policy(rules: rules, groups: [RuleGroup(id: "g", enabled: true, isBlocklist: true)]))
        let flow = Flow(
            id: "f", process: ProcessIdentity(path: "/app", codeIdentifier: "x"), userID: 501, direction: .outgoing, transport: .tcp,
            remoteAddress: "203.0.113.5", remotePort: 443, verifiedHostnames: ["ads.example.com"])
        XCTAssertEqual(engine.evaluate(flow).action, .deny)
    }

    // MARK: IP / CIDR lists

    func testAddressListMixedFamiliesRangesAndCIDR() throws {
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
        XCTAssertEqual(
            r.entries.map(\.text),
            ["203.0.113.7", "198.51.100.0/24", "192.0.2.10-192.0.2.20", "2001:db8::1", "2001:db8:abcd::/48", "2001:db8::10-2001:db8::20", "10.0.0.0/8"])
        XCTAssertEqual(r.entries.map(\.kind), [.address, .cidr, .range, .address, .cidr, .range, .cidr])
        XCTAssertEqual(r.ipv4Count, 4)
        XCTAssertEqual(r.ipv6Count, 3)
        XCTAssertEqual(r.duplicateCount, 1)
        XCTAssertEqual(r.commentCount, 2)
        XCTAssertTrue(r.rejectedLineNumbers.isEmpty)
    }

    func testAddressListMalformedLinesRejectedByNumber() throws {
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
        XCTAssertEqual(r.entries.map(\.text), ["1.2.3.4", "5.6.7.8"])
        XCTAssertEqual(r.rejectedLineNumbers, Array(2...12))
    }

    func testAddressListRefusesWholeAddressSpace() throws {
        let r = try AddressListParser.parse(data("0.0.0.0/0\n::/0\n0.0.0.0-255.255.255.255\n::-ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff\n1.1.1.1\n"))
        XCTAssertEqual(r.entries.map(\.text), ["1.1.1.1"])
        XCTAssertEqual(r.wholeSpaceEntryCount, 4)
    }

    func testAddressListSingleElementRangeBecomesAddress() throws {
        let r = try AddressListParser.parse(data("9.9.9.9-9.9.9.9\n"))
        XCTAssertEqual(r.entries, [AddressListEntry(kind: .address, text: "9.9.9.9", isIPv6: false)])
    }

    func testAddressListRulesAreAcceptedByPolicyCoreAndMatch() throws {
        let r = try AddressListParser.parse(
            data("203.0.113.7\n198.51.100.0/24\n192.0.2.10-192.0.2.20\n2001:db8::1\n2001:db8:abcd::/48\n2001:db8::10-2001:db8::20\n"))
        let rules = AddressListParser.rules(from: r, groupID: "ips")
        XCTAssertEqual(rules.count, 6)
        XCTAssertTrue(rules.allSatisfy { $0.action == .deny && $0.groupID == "ips" })
        let engineBase = try PolicyEngine(policy: Policy(rules: rules, groups: [RuleGroup(id: "ips", enabled: true, isBlocklist: true)]))
        func action(_ address: String) -> Action {
            var e = engineBase
            return e.evaluate(
                Flow(
                    id: "f", process: ProcessIdentity(path: "/app", codeIdentifier: "x"), userID: 501, direction: .outgoing, transport: .tcp,
                    remoteAddress: address, remotePort: 443)
            ).action
        }
        XCTAssertEqual(action("203.0.113.7"), .deny)
        XCTAssertEqual(action("198.51.100.200"), .deny)
        XCTAssertEqual(action("192.0.2.15"), .deny)
        XCTAssertEqual(action("2001:db8::1"), .deny)
        XCTAssertEqual(action("2001:db8:abcd:1::5"), .deny)
        XCTAssertEqual(action("2001:db8::18"), .deny)
        XCTAssertNotEqual(action("192.0.2.21"), .deny)
        XCTAssertNotEqual(action("203.0.113.8"), .deny)
        XCTAssertNotEqual(action("2001:db8::21"), .deny)
    }

    // MARK: sniffing

    func testSniffsAdblockAddressListAndKeepsOtherFormats() throws {
        func detect(_ s: String, _ type: String? = "text/plain") throws -> ContentFormat { try ContentSniffer.detect(data(s), contentType: type) }
        XCTAssertEqual(try detect("[Adblock Plus 2.0]\n! x\n||a.example^\n"), .adblock)
        XCTAssertEqual(try detect("! only\n||a.example^\n||b.example^\nexample.org##.x\n"), .adblock)
        XCTAssertEqual(try detect("@@||a.example^\n||b.example^\n"), .adblock)
        XCTAssertEqual(try detect("# ips\n1.2.3.4\n10.0.0.0/8\n2001:db8::/32\n"), .addressList)
        XCTAssertEqual(try detect("1.2.3.4\n1.2.3.5\nfoo\n1.2.3.6\n1.2.3.7\n1.2.3.8\n"), .addressList, "one stray line in six stays an address list")
        XCTAssertEqual(try detect("ads.example.com\ntrack.example.net\n"), .domainList)
        XCTAssertEqual(try detect("0.0.0.0 ads.example.com\n127.0.0.1 t.example.net\n"), .domainList)
        XCTAssertEqual(try detect("! comment\nads.example.com\n"), .domainList)
        XCTAssertEqual(try detect("{\"name\": \"x\", \"denied-remote-addresses\": []}", "application/json"), .lsrules)
        XCTAssertEqual(try detect("1.2.3.4\nfoo\nbar\nbaz\n"), .domainList, "mostly not addresses")
        XCTAssertThrowsError(try detect("<!DOCTYPE html><html>||a.example^"))
    }

    func testSniffingIgnoresATruncatedLastLine() throws {
        var s = ""
        while s.utf8.count < 4090 { s += "1.2.3.4\n" }
        s += "999.9"  // cut inside the 4096-byte head
        let body = Data((s + String(repeating: "9", count: 100) + "\n").utf8)
        XCTAssertGreaterThan(body.count, 4096)
        XCTAssertEqual(try ContentSniffer.detect(body, contentType: nil), .addressList)
    }

    // MARK: updater integration

    func testUpdaterAppliesAdblockAndAddressListsAndKeepsCounts() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("subs-lists-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = MutableClock(Date(timeIntervalSince1970: 1_800_000_000))
        let store = try SubscriptionStore(directory: dir)
        let updater = SubscriptionUpdater(
            store: store, fetcher: HTTPSFetcher(limits: FetchLimits(), protocolClasses: [StubProtocol.self]), clock: { clock.now })
        func reply(_ s: String) -> StubProtocol.Reply { .init(status: 200, headers: ["Content-Type": "text/plain"], body: Data(s.utf8)) }
        let policy = Policy(rules: [], groups: [RuleGroup(id: "ab", enabled: true, isBlocklist: true), RuleGroup(id: "ip", enabled: true, isBlocklist: true)])
        try await updater.add(SubscriptionConfig(id: "ab", url: "https://lists.example.com/ab.txt", kind: .blocklist, groupID: "ab", updateInterval: 3600))
        try await updater.add(SubscriptionConfig(id: "ip", url: "https://lists.example.com/ip.txt", kind: .blocklist, groupID: "ip", updateInterval: 3600))
        StubProtocol.reset { req in
            req.url!.path.hasSuffix("ab.txt")
                ? reply("[Adblock Plus 2.0]\n||ads.example.com^\n||keep.example.com^\n@@||keep.example.com^\nsite.com##.x\n||x.com/path^\n")
                : reply("203.0.113.7\n198.51.100.0/24\n2001:db8::/32\nnot-an-address\n")
        }
        var current = policy
        let first = try await updater.update(id: "ab", policy: current)
        current = first.policy
        XCTAssertEqual(first.outcome, .updated(ruleCount: 1))
        XCTAssertEqual(current.rules.map { $0.destination?.value }, ["ads.example.com"])
        let second = try await updater.update(id: "ip", policy: current)
        current = second.policy
        XCTAssertEqual(second.outcome, .updated(ruleCount: 3))
        XCTAssertEqual(current.rules.filter { $0.groupID == "ip" }.count, 3)
        _ = try PolicyEngine(policy: current)
        let state = try store.load()
        XCTAssertEqual(state.first { $0.config.id == "ab" }?.state.parseCounts?["cosmeticRulesIgnored"], 1)
        XCTAssertEqual(state.first { $0.config.id == "ab" }?.state.parseCounts?["unsupportedRules"], 1)
        XCTAssertEqual(state.first { $0.config.id == "ab" }?.state.rejectedLineCount, 1)
        XCTAssertEqual(state.first { $0.config.id == "ip" }?.state.parseCounts?["ipv6"], 1)
        XCTAssertEqual(state.first { $0.config.id == "ip" }?.state.rejectedLineCount, 1)
    }

    func testUpdaterRejectsNewFormatsForRuleGroupsAndEmptyResults() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("subs-lists-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = MutableClock(Date(timeIntervalSince1970: 1_800_000_000))
        let updater = SubscriptionUpdater(
            store: try SubscriptionStore(directory: dir), fetcher: HTTPSFetcher(limits: FetchLimits(), protocolClasses: [StubProtocol.self]),
            clock: { clock.now })
        let policy = Policy(rules: [], groups: [RuleGroup(id: "g", enabled: true, isBlocklist: false), RuleGroup(id: "b", enabled: true, isBlocklist: true)])
        try await updater.add(SubscriptionConfig(id: "rg", url: "https://lists.example.com/a", kind: .ruleGroup, groupID: "g", updateInterval: 3600))
        try await updater.add(SubscriptionConfig(id: "bl", url: "https://lists.example.com/b", kind: .blocklist, groupID: "b", updateInterval: 3600))
        StubProtocol.reset { _ in .init(status: 200, headers: ["Content-Type": "text/plain"], body: Data("||a.example^\n".utf8)) }
        var r = try await updater.update(id: "rg", policy: policy)
        guard case .failed(let m1) = r.outcome else { return XCTFail("rule group must refuse adblock") }
        XCTAssertTrue(m1.contains("Adblock"))
        StubProtocol.reset { _ in .init(status: 200, headers: ["Content-Type": "text/plain"], body: Data("example.com##.x\n||x.com/p^\n".utf8)) }
        r = try await updater.update(id: "bl", policy: policy)
        guard case .failed(let m2) = r.outcome else { return XCTFail("only cosmetic and unsupported rules must fail") }
        XCTAssertTrue(m2.contains("no blockable domains"))
        StubProtocol.reset { _ in .init(status: 200, headers: ["Content-Type": "text/plain"], body: Data("0.0.0.0/0\n::/0\n".utf8)) }
        r = try await updater.update(id: "bl", policy: policy, force: true)
        guard case .failed(let m3) = r.outcome else { return XCTFail("whole-space list must fail") }
        XCTAssertTrue(m3.contains("no valid addresses"))
        XCTAssertTrue(r.policy.rules.isEmpty)
    }
}
