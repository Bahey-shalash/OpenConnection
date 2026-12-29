import CryptoKit
import Foundation
import SharedTestSupport
import Testing

@testable import TrafficStats

/// `PublicSuffixList`: the bundled list and its provenance, the matching algorithm and the parser.
struct PublicSuffixListTests {
    var psl: PublicSuffixList { PublicSuffixList.bundled! }
    @Test("bundled list is pinned with source and hash")
    func bundledListIsPinnedWithSourceAndHash() throws {
        let source = try PublicSuffixList.source(in: .module)
        #expect(source.sourceURL == "https://publicsuffix.org/list/public_suffix_list.dat")
        #expect(source.sha256.count == 64)
        let url = try #require(Bundle.module.url(forResource: "public_suffix_list", withExtension: "dat"))
        let data = try Data(contentsOf: url)
        #expect(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == source.sha256)
        #expect(data.count == source.bytes)
        #expect(throws: Never.self) { try PublicSuffixList.loadBundled() }
        #expect(throws: PublicSuffixList.LoadError.missingResource) { try PublicSuffixList.load(from: Bundle(for: BundleMarker.self)) }
        #expect(PublicSuffixList.bundled != nil)
        #expect(psl.ruleCount > 9000, "the real list has thousands of rules")
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("VERSION: \(source.listVersion)"))
        #expect(text.contains(source.listCommit))
    }

    @Test("a public suffix is not the registrable domain of the sites below it")
    func aPublicSuffixIsNotTheRegistrableDomainOfTheSitesBelowIt() {
        #expect(psl.registrableDomain(of: "www.bbc.co.uk") == "bbc.co.uk")
        #expect(psl.registrableDomain(of: "bbc.co.uk") == "bbc.co.uk")
        #expect(psl.publicSuffix(of: "www.bbc.co.uk") == "co.uk")
        #expect(psl.registrableDomain(of: "co.uk") == nil, "a bare public suffix has no registrable domain")
        #expect(psl.registrableDomain(of: "a.b.c.example.com.au") == "example.com.au")
        #expect(psl.registrableDomain(of: "x.example.com") == "example.com")
        #expect(psl.registrableDomain(of: "example.com") == "example.com")
    }

    @Test("wildcard and exception rules from the real list")
    func wildcardAndExceptionRulesFromTheRealList() {
        // "*.ck" makes every second-level name a suffix, "!www.ck" carves out one exception.
        #expect(psl.publicSuffix(of: "foo.ck") == "foo.ck")
        #expect(psl.registrableDomain(of: "a.foo.ck") == "a.foo.ck")
        #expect(psl.registrableDomain(of: "foo.ck") == nil)
        #expect(psl.registrableDomain(of: "www.ck") == "www.ck")
        #expect(psl.publicSuffix(of: "www.ck") == "ck")
        #expect(psl.registrableDomain(of: "x.www.ck") == "www.ck")
        #expect(psl.registrableDomain(of: "x.foo.kawasaki.jp") == "x.foo.kawasaki.jp")
        #expect(psl.registrableDomain(of: "city.kawasaki.jp") == "city.kawasaki.jp")
        #expect(psl.registrableDomain(of: "www.city.kawasaki.jp") == "city.kawasaki.jp")
        #expect(psl.registrableDomain(of: "ec2.us-east-1.compute.amazonaws.com", sections: .includingPrivate) == "ec2.us-east-1.compute.amazonaws.com")
    }

    /// The short check has to say what the whole algorithm says, for every rule of the real list and the names around it.
    @Test("the check for a public suffix agrees with the registrable domain", arguments: [PublicSuffixList.Sections.icannOnly, .includingPrivate])
    func thePublicSuffixCheckAgrees(sections: PublicSuffixList.Sections) throws {
        let list = try PublicSuffixList.loadBundled()
        let rules = Set(list.normal.keys).union(list.wildcard.keys).union(list.exception.keys)
        var wrong: [String] = []
        for rule in rules {
            for name in [rule, "a." + rule, "b.a." + rule] where name.contains(".") {
                if list.isPublicSuffix(name, sections: sections) != (list.registrableDomain(of: name, sections: sections) == nil) { wrong.append(name) }
            }
        }
        #expect(wrong.isEmpty, "\(wrong.prefix(5))")
        #expect(list.isPublicSuffix("co.uk", sections: sections) && !list.isPublicSuffix("bbc.co.uk", sections: sections))
        #expect(list.isPublicSuffix("github.io", sections: sections) == (sections == .includingPrivate), "lists block such hosts on purpose")
    }

    @Test("synthetic list covers all rule kinds")
    func syntheticListCoversAllRuleKinds() {
        let list = PublicSuffixList(
            parsing: """
                // comment
                com
                uk
                co.uk
                *.sch.uk
                !city.sch.uk
                // ===BEGIN PRIVATE DOMAINS===
                hosting.example
                // ===END PRIVATE DOMAINS===
                """)
        #expect(list.registrableDomain(of: "a.b.example.com") == "example.com")
        #expect(list.registrableDomain(of: "a.bbc.co.uk") == "bbc.co.uk")
        #expect(list.registrableDomain(of: "x.school.sch.uk") == "x.school.sch.uk", "wildcard makes school.sch.uk a suffix")
        #expect(list.registrableDomain(of: "x.city.sch.uk") == "city.sch.uk", "exception cancels the wildcard for that name")
        #expect(list.registrableDomain(of: "sch.uk") == "sch.uk", "a wildcard makes only the names below it suffixes")
        #expect(list.registrableDomain(of: "unknown.zz") == "unknown.zz", "implicit * rule")
        #expect(list.registrableDomain(of: "zz") == nil)
        #expect(
            list.registrableDomain(of: "a.b.hosting.example") == "hosting.example",
            "private rules are ignored by default; the implicit rule makes 'example' the suffix")
        #expect(list.registrableDomain(of: "a.b.hosting.example", sections: .includingPrivate) == "b.hosting.example")
    }

    @Test("private section is opt in")
    func privateSectionIsOptIn() {
        #expect(psl.registrableDomain(of: "alice.github.io") == "github.io")
        #expect(psl.registrableDomain(of: "alice.github.io", sections: .includingPrivate) == "alice.github.io")
        #expect(psl.registrableDomain(of: "github.io", sections: .includingPrivate) == nil)
        #expect(psl.registrableDomain(of: "bucket.s3.amazonaws.com") == "amazonaws.com")
        #expect(psl.registrableDomain(of: "bucket.s3.amazonaws.com", sections: .includingPrivate) == "bucket.s3.amazonaws.com")
    }

    @Test("section markers are tracked in order")
    func sectionMarkersAreTrackedInOrder() {
        let list = PublicSuffixList(
            parsing:
                "// ===BEGIN ICANN DOMAINS===\nicann.test\n// ===END ICANN DOMAINS===\n// ===BEGIN PRIVATE DOMAINS===\nprivate.test\n// ===END "
                + "PRIVATE DOMAINS===\nafter.test\n"
        )
        #expect(list.publicSuffix(of: "a.icann.test") == "icann.test")
        #expect(list.publicSuffix(of: "a.private.test") == "test", "private-section rule ignored when ICANN only")
        #expect(list.publicSuffix(of: "a.private.test", sections: .includingPrivate) == "private.test")
        #expect(list.publicSuffix(of: "a.after.test") == "after.test", "rules after the private end marker are ICANN-class again")
    }

    @Test("input is normalised and non-domains have no registrable domain")
    func inputIsNormalisedAndNonDomainsHaveNoRegistrableDomain() {
        #expect(psl.registrableDomain(of: "WWW.BBC.CO.UK") == "bbc.co.uk")
        #expect(psl.registrableDomain(of: "www.example.com.") == "example.com")
        #expect(psl.registrableDomain(of: "") == nil)
        #expect(psl.registrableDomain(of: ".") == nil)
        #expect(psl.registrableDomain(of: ".com") == nil)
        #expect(psl.registrableDomain(of: "a..com") == nil)
        #expect(psl.registrableDomain(of: "localhost") == nil)
        #expect(psl.registrableDomain(of: "192.168.1.10") == nil)
        #expect(psl.registrableDomain(of: "2001:db8::1") == nil)
        #expect(psl.registrableDomain(of: String(repeating: "a.", count: 600) + "com") == nil)
    }

    @Test("internationalized names")
    func internationalizedNames() {
        // 公司.cn is a suffix in the list (Unicode form); hosts may arrive as Unicode or ACE.
        #expect(psl.registrableDomain(of: "www.example.公司.cn") == "example.xn--55qx5d.cn")
        #expect(psl.registrableDomain(of: "www.example.xn--55qx5d.cn") == "example.xn--55qx5d.cn")
        #expect(psl.registrableDomain(of: "www.münchen.de") == "xn--mnchen-3ya.de")
        #expect(psl.publicSuffix(of: "www.example.中国") == "xn--fiqs8s")
        #expect(psl.registrableDomain(of: "公司.cn") == nil)
    }

    @Test("parser skips malformed rules and ignores trailing text")
    func parserSkipsMalformedRulesAndIgnoresTrailingText() {
        let list = PublicSuffixList(parsing: "good.test   trailing words\n\n!\n*.\n**.bad\nfoo*.bar\n\t\ttabbed.test\n")
        #expect(list.publicSuffix(of: "a.good.test") == "good.test")
        #expect(list.publicSuffix(of: "a.tabbed.test") == "tabbed.test")
        #expect(list.ruleCount == 2)
    }
}

private final class BundleMarker {}
