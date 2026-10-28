import XCTest
import CryptoKit
@testable import TrafficStats

final class PublicSuffixTests: XCTestCase {
    var psl: PublicSuffixList { PublicSuffixList.bundled! }

    // MARK: bundled copy and provenance

    func testBundledListIsPinnedWithSourceAndHash() throws {
        let source = try PublicSuffixList.bundledSource()
        XCTAssertEqual(source.sourceURL, "https://publicsuffix.org/list/public_suffix_list.dat")
        XCTAssertEqual(source.sha256.count, 64)
        let url = try XCTUnwrap(Bundle.module.url(forResource: "public_suffix_list", withExtension: "dat"))
        let data = try Data(contentsOf: url)
        XCTAssertEqual(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(), source.sha256)
        XCTAssertEqual(data.count, source.bytes)
        XCTAssertNoThrow(try PublicSuffixList.loadBundled())
        XCTAssertNotNil(PublicSuffixList.bundled)
        XCTAssertGreaterThan(psl.ruleCount, 9000, "the real list has thousands of rules")
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("VERSION: \(source.listVersion)"))
        XCTAssertTrue(text.contains(source.listCommit))
    }

    // MARK: the reported defect

    func testCoUkIsNoLongerTheDomainOfBBC() {
        XCTAssertEqual(psl.registrableDomain(of: "www.bbc.co.uk"), "bbc.co.uk")
        XCTAssertEqual(psl.registrableDomain(of: "bbc.co.uk"), "bbc.co.uk")
        XCTAssertEqual(psl.publicSuffix(of: "www.bbc.co.uk"), "co.uk")
        XCTAssertNil(psl.registrableDomain(of: "co.uk"), "a bare public suffix has no registrable domain")
        XCTAssertEqual(psl.registrableDomain(of: "a.b.c.example.com.au"), "example.com.au")
        XCTAssertEqual(psl.registrableDomain(of: "x.example.com"), "example.com")
        XCTAssertEqual(psl.registrableDomain(of: "example.com"), "example.com")
    }

    func testStatsGroupBBCUnderItsOwnDomain() throws {
        var h = try TrafficHistory()
        let traffic: [(String, UInt64)] = [("www.bbc.co.uk", 100), ("static.files.bbc.co.uk", 200), ("www.theguardian.co.uk", 500)]
        for (i, (host, bytes)) in traffic.enumerated() {
            h.apply(.event(.open(at: 1_800_000_000, connectionID: "c\(i)", codeIdentity: "app", host: host, outcome: .allowed)))
            h.apply(.event(.data(at: 1_800_000_000, connectionID: "c\(i)", bytesIn: bytes, bytesOut: 0)))
        }
        XCTAssertEqual(h.topDomains(windowSeconds: nil).map(\.name), ["theguardian.co.uk", "bbc.co.uk"])
        XCTAssertEqual(h.counters(.domain, name: "bbc.co.uk").bytesIn, 300)
        XCTAssertEqual(h.counters(.domain, name: "bbc.co.uk").connections, 2)
        XCTAssertEqual(h.counters(.domain, name: "co.uk").connections, 0)
        // The adapter's own domain still wins, and the old behaviour remains selectable.
        var legacy = HistoryConfiguration()
        legacy.domainGrouping = .lastTwoLabels
        var l = try TrafficHistory(configuration: legacy)
        l.apply(.event(.open(at: 1_800_000_000, connectionID: "x", codeIdentity: "app", host: "www.bbc.co.uk", outcome: .allowed)))
        XCTAssertEqual(l.counters(.domain, name: "co.uk").connections, 1)
        var explicit = try TrafficHistory()
        explicit.apply(
            .event(.open(at: 1_800_000_000, connectionID: "y", codeIdentity: "app", host: "www.bbc.co.uk", domain: "Custom.Example", outcome: .allowed)))
        XCTAssertEqual(explicit.counters(.domain, name: "custom.example").connections, 1)
    }

    // MARK: algorithm: wildcard, exception, defaults, sections

    func testWildcardAndExceptionRulesFromTheRealList() {
        // "*.ck" makes every second-level name a suffix, "!www.ck" carves out one exception.
        XCTAssertEqual(psl.publicSuffix(of: "foo.ck"), "foo.ck")
        XCTAssertEqual(psl.registrableDomain(of: "a.foo.ck"), "a.foo.ck")
        XCTAssertNil(psl.registrableDomain(of: "foo.ck"))
        XCTAssertEqual(psl.registrableDomain(of: "www.ck"), "www.ck")
        XCTAssertEqual(psl.publicSuffix(of: "www.ck"), "ck")
        XCTAssertEqual(psl.registrableDomain(of: "x.www.ck"), "www.ck")
        XCTAssertEqual(psl.registrableDomain(of: "x.foo.kawasaki.jp"), "x.foo.kawasaki.jp")
        XCTAssertEqual(psl.registrableDomain(of: "city.kawasaki.jp"), "city.kawasaki.jp")
        XCTAssertEqual(psl.registrableDomain(of: "www.city.kawasaki.jp"), "city.kawasaki.jp")
        XCTAssertEqual(psl.registrableDomain(of: "ec2.us-east-1.compute.amazonaws.com", sections: .includingPrivate), "ec2.us-east-1.compute.amazonaws.com")
    }

    func testSyntheticListCoversAllRuleKinds() {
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
        XCTAssertEqual(list.registrableDomain(of: "a.b.example.com"), "example.com")
        XCTAssertEqual(list.registrableDomain(of: "a.bbc.co.uk"), "bbc.co.uk")
        XCTAssertEqual(list.registrableDomain(of: "x.school.sch.uk"), "x.school.sch.uk", "wildcard makes school.sch.uk a suffix")
        XCTAssertEqual(list.registrableDomain(of: "x.city.sch.uk"), "city.sch.uk", "exception cancels the wildcard for that name")
        XCTAssertEqual(list.registrableDomain(of: "sch.uk"), "sch.uk", "a wildcard makes only the names below it suffixes")
        XCTAssertEqual(list.registrableDomain(of: "unknown.zz"), "unknown.zz", "implicit * rule")
        XCTAssertNil(list.registrableDomain(of: "zz"))
        XCTAssertEqual(
            list.registrableDomain(of: "a.b.hosting.example"), "hosting.example",
            "private rules are ignored by default; the implicit rule makes 'example' the suffix")
        XCTAssertEqual(list.registrableDomain(of: "a.b.hosting.example", sections: .includingPrivate), "b.hosting.example")
    }

    func testPrivateSectionIsOptIn() {
        XCTAssertEqual(psl.registrableDomain(of: "alice.github.io"), "github.io")
        XCTAssertEqual(psl.registrableDomain(of: "alice.github.io", sections: .includingPrivate), "alice.github.io")
        XCTAssertNil(psl.registrableDomain(of: "github.io", sections: .includingPrivate))
        XCTAssertEqual(psl.registrableDomain(of: "bucket.s3.amazonaws.com"), "amazonaws.com")
        XCTAssertEqual(psl.registrableDomain(of: "bucket.s3.amazonaws.com", sections: .includingPrivate), "bucket.s3.amazonaws.com")
    }

    func testSectionMarkersAreTrackedInOrder() {
        let list = PublicSuffixList(
            parsing:
                "// ===BEGIN ICANN DOMAINS===\nicann.test\n// ===END ICANN DOMAINS===\n// ===BEGIN PRIVATE DOMAINS===\nprivate.test\n// ===END "
                + "PRIVATE DOMAINS===\nafter.test\n"
        )
        XCTAssertEqual(list.publicSuffix(of: "a.icann.test"), "icann.test")
        XCTAssertEqual(list.publicSuffix(of: "a.private.test"), "test", "private-section rule ignored when ICANN only")
        XCTAssertEqual(list.publicSuffix(of: "a.private.test", sections: .includingPrivate), "private.test")
        XCTAssertEqual(list.publicSuffix(of: "a.after.test"), "after.test", "rules after the private end marker are ICANN-class again")
    }

    func testInputNormalizationAndNonDomains() {
        XCTAssertEqual(psl.registrableDomain(of: "WWW.BBC.CO.UK"), "bbc.co.uk")
        XCTAssertEqual(psl.registrableDomain(of: "www.example.com."), "example.com")
        XCTAssertNil(psl.registrableDomain(of: ""))
        XCTAssertNil(psl.registrableDomain(of: "."))
        XCTAssertNil(psl.registrableDomain(of: ".com"))
        XCTAssertNil(psl.registrableDomain(of: "a..com"))
        XCTAssertNil(psl.registrableDomain(of: "localhost"))
        XCTAssertNil(psl.registrableDomain(of: "192.168.1.10"))
        XCTAssertNil(psl.registrableDomain(of: "2001:db8::1"))
        XCTAssertNil(psl.registrableDomain(of: String(repeating: "a.", count: 600) + "com"))
    }

    func testInternationalizedNames() {
        // 公司.cn is a suffix in the list (Unicode form); hosts may arrive as Unicode or ACE.
        XCTAssertEqual(psl.registrableDomain(of: "www.example.公司.cn"), "example.xn--55qx5d.cn")
        XCTAssertEqual(psl.registrableDomain(of: "www.example.xn--55qx5d.cn"), "example.xn--55qx5d.cn")
        XCTAssertEqual(psl.registrableDomain(of: "www.münchen.de"), "xn--mnchen-3ya.de")
        XCTAssertEqual(psl.publicSuffix(of: "www.example.中国"), "xn--fiqs8s")
        XCTAssertNil(psl.registrableDomain(of: "公司.cn"))
    }

    func testPunycodeKnownVectors() {
        func enc(_ s: String) -> String? { Punycode.encode(Array(s.unicodeScalars)) }
        XCTAssertEqual(enc("bücher"), "bcher-kva")
        XCTAssertEqual(enc("münchen"), "mnchen-3ya")
        XCTAssertEqual(enc("公司"), "55qx5d")
        XCTAssertEqual(enc("中国"), "fiqs8s")
        XCTAssertEqual(enc("ドメイン名例"), "eckwd4c7cu47r2wf")
        XCTAssertEqual(enc("☃"), "n3h")
    }

    func testParserSkipsMalformedRulesAndIgnoresTrailingText() {
        let list = PublicSuffixList(parsing: "good.test   trailing words\n\n!\n*.\n**.bad\nfoo*.bar\n\t\ttabbed.test\n")
        XCTAssertEqual(list.publicSuffix(of: "a.good.test"), "good.test")
        XCTAssertEqual(list.publicSuffix(of: "a.tabbed.test"), "tabbed.test")
        XCTAssertEqual(list.ruleCount, 2)
    }
}
