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
}
