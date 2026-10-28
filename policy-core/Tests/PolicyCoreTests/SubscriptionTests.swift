import Foundation
import XCTest
@testable import PolicyCore

final class SubscriptionTests: XCTestCase {
    func testStrictDomainAndHostsParsing() throws {
        let result = try BlocklistParser.parse(
            Data(
                """
                # comment
                EXAMPLE.com.
                0.0.0.0 tracker.example ads.example # hosts
                127.0.0.1 localhost
                example.com
                https://malicious.example
                *.wildcard.example
                good.example bad..example
                ::1 ipv6.example
                """.utf8))
        XCTAssertEqual(result.domains, ["ads.example", "example.com", "ipv6.example", "tracker.example"])
        XCTAssertEqual(result.rejectedLineNumbers, [6, 7, 8])
        let rules = BlocklistParser.rules(from: result, groupID: "privacy")
        XCTAssertEqual(rules.count, 4)
        XCTAssertEqual(rules.first?.id, BlocklistParser.rules(from: result, groupID: "privacy").first?.id)
        XCTAssertNotEqual(rules.first?.id, BlocklistParser.rules(from: result, groupID: "other").first?.id)
        XCTAssertThrowsError(try BlocklistParser.parse(Data([0xff])))
    }
    func testSubscriptionURLBoundary() throws {
        XCTAssertEqual(try BlocklistParser.validateSubscriptionURL("https://example.com/list.txt").scheme, "https")
        for value in [
            "http://example.com/list", "https://user:password@example.com/list", "file:///etc/hosts", "https:///", "https://example.com/list#fragment"
        ] {
            XCTAssertThrowsError(try BlocklistParser.validateSubscriptionURL(value), value)
        }
    }
    func testThreeMergeStrategiesAndStatePreservation() throws {
        var existing = Rule(id: "old", action: .deny, destination: Destination(.domain, "example.com"))
        existing.enabled = false
        existing.groupID = "list"
        var other = Rule(id: "other", action: .allow)
        other.groupID = "other-group"
        let incoming = Rule(id: "new", action: .deny, destination: Destination(.domain, "example.com"))
        let policy = Policy(rules: [existing, other], groups: [RuleGroup(id: "list"), RuleGroup(id: "other-group")])
        let retained = try RuleImporter.merge([incoming], into: policy, groupID: "list", strategy: .retainExisting)
        XCTAssertEqual(retained.rules.first?.id, "old")
        XCTAssertEqual(retained.rules.first?.enabled, false)
        let preferred = try RuleImporter.merge([incoming], into: policy, groupID: "list", strategy: .preferImported)
        XCTAssertFalse(preferred.rules.contains { $0.id == "old" })
        XCTAssertTrue(preferred.rules.contains { $0.id == "new" && $0.enabled == nil })
        let replaced = try RuleImporter.merge([], into: policy, groupID: "list", strategy: .replaceGroup)
        XCTAssertEqual(replaced.rules.map(\.id), ["other"])
        XCTAssertThrowsError(try RuleImporter.merge([incoming], into: policy, groupID: "missing", strategy: .replaceGroup))
        var collision = incoming
        collision.id = "other"
        XCTAssertThrowsError(try RuleImporter.merge([collision], into: policy, groupID: "list", strategy: .preferImported))
    }

    /// Pins invariants.md M18: `!` lines are skipped; IP addresses, names with an underscore, lines over 4,096 bytes and malformed
    /// lines are rejected by line number; trailing dots go and IDN names become ACE; more than 16 MiB is refused.
    func testSkippedRejectedAndNormalizedLines() throws {
        let long = String(repeating: "a", count: 4_090) + ".example"
        let text = ["! adblock header", "192.0.2.1", "0.0.0.0 192.0.2.2", "my_host.example", long, "B\u{FC}cher.Example.", "ok.example", "ok.example"]
        let result = try BlocklistParser.parse(Data(text.joined(separator: "\n").utf8))
        XCTAssertEqual(result.domains, ["ok.example", "xn--bcher-kva.example"])
        XCTAssertEqual(result.rejectedLineNumbers, [2, 3, 4, 5])
        XCTAssertThrowsError(try BlocklistParser.parse(Data(repeating: UInt8(ascii: "a"), count: 16 * 1024 * 1024 + 1)))
    }

    /// BUG-SUB-02: CRLF and CR lists number their lines like LF lists.
    func testRejectedLineNumbersAreTheSameForCRLFAndCR() throws {
        let lines = ["ok.example", "bad_name.example", "also.example", "bad_two.example"]
        for separator in ["\n", "\r\n", "\r"] {
            let result = try BlocklistParser.parse(Data(lines.joined(separator: separator).utf8))
            XCTAssertEqual(result.rejectedLineNumbers, [2, 4], "separator \(separator.debugDescription)")
            XCTAssertEqual(result.domains, ["also.example", "ok.example"])
        }
        XCTAssertEqual(BlocklistParser.splitLines("a\r\nb\r\n\r\nc"), ["a", "b", "", "c"])
    }
}
