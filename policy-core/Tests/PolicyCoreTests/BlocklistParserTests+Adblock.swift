import Foundation
import Testing
@testable import PolicyCore

/// The part of the Adblock syntax that names a domain, alone and mixed with the other forms: what blocks, what is counted and what is refused.
extension BlocklistParserTests {
    private func data(_ s: String) -> Data { Data(s.utf8) }

    @Test("basic blocks are read and comments, the header and cosmetic rules are counted")
    func basicBlockCommentsHeaderAndCosmetic() throws {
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
        let r = try BlocklistParser.parse(data(list))
        #expect(r.domains == ["ads.example.com", "mixed.case.example", "tracker.example.net"])
        #expect(r.cosmeticRuleCount == 4)
        #expect(r.unsupportedRuleCount == 0)
        #expect(r.rejectedLineNumbers.isEmpty)
    }

    @Test("exceptions remove the domain and its subdomains")
    func exceptionsRemoveDomainAndSubdomains() throws {
        let list = """
            ||ads.example.com^
            ||a.cdn.example.com^
            ||b.cdn.example.com^
            ||keep.net^
            @@||ads.example.com^
            @@||cdn.example.com^$important
            @@||unrelated.org^
            """
        let r = try BlocklistParser.parse(data(list))
        #expect(r.domains == ["keep.net"])
        #expect(r.domainsRemovedByExceptions == 3)
        #expect(r.exceptionDomains == ["ads.example.com", "cdn.example.com", "unrelated.org"])
        #expect(r.unrepresentableExceptions == 0)
    }

    @Test("an exception below a blocked parent is reported, not applied")
    func exceptionBelowBlockedParentIsReportedNotApplied() throws {
        let r = try BlocklistParser.parse(data("||example.com^\n@@||good.example.com^\n"))
        #expect(r.domains == ["example.com"])
        #expect(r.unrepresentableExceptions == 1)
    }

    @Test("an important exception removes an important block")
    func anImportantExceptionRemovesAnImportantBlock() throws {
        let list = "||example.com^$important\n||a.other.example^$important\n@@||example.com^$important\n@@||other.example^$document,important\n||z.example^\n"
        let result = try BlocklistParser.parse(Data(list.utf8))
        #expect(result.domains == ["z.example"])
        #expect(result.domainsRemovedByExceptions == 2)
    }
    @Test("an important exception lifts an important block only for its own name")
    func anImportantExceptionLiftsAnImportantBlockOnlyForItsOwnName() throws {
        let list = """
            ||example.com^$important
            ||a.example.com^$important
            ||b.example.com^$important
            ||nota.example.com^$important
            @@||a.example.com^$important
            """
        let result = try BlocklistParser.parse(Data(list.utf8))
        #expect(result.domains == ["b.example.com", "example.com", "nota.example.com"])
        #expect(result.unrepresentableExceptions == 1, "the block of the parent still covers the name")
    }
    /// BUG-SUB-04: an ordinary exception does not remove a `$important` block, and still removes an ordinary one.
    @Test("an exception does not remove an important block")
    func exceptionDoesNotRemoveAnImportantBlock() throws {
        let list = "||locked.example.com^$important\n||plain.example.com^\n@@||locked.example.com^\n@@||plain.example.com^\n"
        let parsed = try BlocklistParser.parse(data(list))
        #expect(parsed.domains == ["locked.example.com"])
        #expect(parsed.unrepresentableExceptions == 0, "that exception is overruled, not beyond what the list can say")
        #expect(parsed.domainsRemovedByExceptions == 1)
    }

    @Test("unsupported shapes are counted, not parsed")
    func unsupportedShapesAreCountedNotParsed() throws {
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
            """
        let r = try BlocklistParser.parse(data(list))
        #expect(r.domains == ["ok.example.com"])
        #expect(r.unsupportedRuleCount == 9, "the pattern that starts with one | and the regular expression are only rejected")
        #expect(r.rejectedLineNumbers == Array(2...12))
        #expect(r.cosmeticRuleCount == 0)
    }

    @Test("an element-hiding exception option counts as cosmetic")
    func elementHidingExceptionOptionCountsAsCosmetic() throws {
        let r = try BlocklistParser.parse(data("||a.example.com^\n@@||a.example.com^$elemhide\n"))
        #expect(r.domains == ["a.example.com"])
        #expect(r.cosmeticRuleCount == 1)
    }

    @Test("malformed domains and oversized lines are numbered as invalid")
    func malformedDomainsAndOversizedLines() throws {
        let long = "||" + String(repeating: "a", count: 5000) + ".com^"
        let list = "||bad_name.example^\n||-.^\n||1.2.3.4^\n||localhost^\n||com^\n||ok.example^\n\(long)\n||exa mple.com^\n||münchen.example^\n"
        let r = try BlocklistParser.parse(data(list))
        #expect(r.domains.contains("ok.example"))
        #expect(r.domains.contains("xn--mnchen-3ya.example"), "IDN domains are stored as ACE")
        #expect(!r.domains.contains("localhost"))
        #expect(r.rejectedLineNumbers == [1, 2, 3, 4, 5, 7, 8], "a space stays inside the host text and fails validation")
        #expect(r.unsupportedRuleCount == 0)
    }

    @Test("CRLF, a byte order mark, duplicates and invalid UTF-8 are handled")
    func handlesCRLFBOMDuplicatesAndInvalidUTF8() throws {
        let r = try BlocklistParser.parse(Data([0xEF, 0xBB, 0xBF]) + data("||a.example^\r\n||a.example^\r\n! c\r\n||b.example^\r\n"))
        #expect(r.domains == ["a.example", "b.example"])
        #expect(throws: (any Error).self) { try BlocklistParser.parse(Data([0xFF, 0xFE, 0x41])) }
        #expect(throws: (any Error).self) { try BlocklistParser.parse(Data(count: 17 * 1024 * 1024)) }
    }

    /// Decided 29 December 2026: a name covers everything below it in every format. A mixed file used to be read as the format most of its
    /// lines had, and the others blocked nothing.
    @Test("a name blocks the same whichever way its line is written, also in one file", arguments: [1, 9])
    func formsMeanTheSameInOneFile(plainLines: Int) throws {
        let plain = (0..<plainLines).map { "plain\($0).example.com" }
        let others = ["||adblock.example.com^", "0.0.0.0 hosts.example.com", "||second.example.com^", "||excepted.example.com^", "@@||excepted.example.com^"]
        let list = plain + others
        let r = try BlocklistParser.parse(data(list.joined(separator: "\n")))
        #expect(r.domains == (plain + ["adblock.example.com", "hosts.example.com", "second.example.com"]).sorted())
        #expect(r.rejectedLineNumbers.isEmpty)
        let rules = BlocklistParser.rules(from: r, groupID: "g1")
        #expect(rules.allSatisfy { $0.destination?.kind == .domain }, "all of them cover the names below")
        // Pins invariants.md D14 and BUG-SUB-03: a list that changes its format keeps the rules of the names it keeps.
        let ids = try ["ads.example.com", "||ads.example.com^", "0.0.0.0 ads.example.com"].map {
            BlocklistParser.rules(from: try BlocklistParser.parse(data($0)), groupID: "g1").map(\.id)
        }
        #expect(ids == Array(repeating: ["b-eu-dL0rphoWZc"], count: 3))
    }

    @Test("a cosmetic rule never blocks its site, also between plain names, and a comment after a name is one")
    func cosmeticRuleNeverBlocksItsSite() throws {
        let r = try BlocklistParser.parse(data("a.example\nb.example\nnews.example##.banner\nc.example ## why\nd.example#why\n||e.example^ # why\n"))
        #expect(r.domains == ["a.example", "b.example", "c.example", "d.example", "e.example"])
        #expect(r.cosmeticRuleCount == 1)
    }

    /// BUG-SUB-02: CRLF and CR lists number their lines like LF lists.
    @Test("line numbers are the same for LF, CRLF and CR", arguments: ["\n", "\r\n", "\r"])
    func lineNumbersAreTheSameForCRLFAndCR(separator: String) throws {
        let lines = ["||ok.example.com^", "||bad_domain^", "||also.example.com^", "||bad2_domain^"]
        let parsed = try BlocklistParser.parse(Data(lines.joined(separator: separator).utf8))
        #expect(parsed.rejectedLineNumbers == [2, 4], "separator \(separator.debugDescription)")
        #expect(parsed.domains == ["also.example.com", "ok.example.com"])
    }

    @Test("the rules are deny-only domain rules that PolicyCore accepts")
    func rulesAreDenyOnlyDomainRulesAcceptedByPolicyCore() throws {
        let r = try BlocklistParser.parse(data("||ads.example.com^\n||t.example.net^\n"))
        let rules = BlocklistParser.rules(from: r, groupID: "g")
        #expect(rules.count == 2)
        #expect(rules.allSatisfy { $0.action == .deny && $0.groupID == "g" && $0.destination?.kind == .domain })
        #expect(Set(rules.map(\.id)).count == 2)
        // Same IDs as the plain-domain list parser would not collide with ours, and are stable across runs.
        #expect(rules.map(\.id) == BlocklistParser.rules(from: r, groupID: "g").map(\.id))
        var engine = try PolicyEngine(policy: Policy(rules: rules, groups: [RuleGroup(id: "g", enabled: true, isBlocklist: true)]))
        let flow = Flow(
            id: "f", process: ProcessIdentity(path: "/app", codeIdentifier: "x"), userID: 501, direction: .outgoing, transport: .tcp,
            remoteAddress: "203.0.113.5", remotePort: 443, verifiedHostnames: ["ads.example.com"],
            timestamp: Date(timeIntervalSince1970: 1_800_000_000))
        #expect(engine.evaluate(flow).action == .deny)
    }
}
