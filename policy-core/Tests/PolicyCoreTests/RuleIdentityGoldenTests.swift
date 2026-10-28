import CryptoKit
import Foundation
import XCTest
@testable import PolicyCore

/// Generated rule IDs (`lsrules-`, `lsbackup-`, `subscription-`) as literal values. Usage counters, history rows, per-rule
/// metadata and a subscription's disabled entries are keyed by them, so any change to a recipe or to `Rule`'s `Codable`
/// layout must fail here first (CC-CORE-05).
final class RuleIdentityGoldenTests: XCTestCase {
    private static let topic = "RuleIDs"

    private struct Golden: Codable, Equatable {
        /// `LSRules/everything.lsrules` imported into group `everything`, in import order.
        var lsrulesImport: [String]
        /// `LSRulesImporter.ruleID(for:groupID:)` of every golden-configuration rule in group `mine`, keyed by the rule's own ID.
        var lsrulesRecipe: [String: String]
        /// `LSBackup/spec.lsbackup` imported, in import order (one rule keeps its `x-openconnection-id`).
        var lsbackupImport: [String]
        /// `LSBackupImporter.derivedID` of every golden-configuration rule, keyed by the rule's own ID.
        var lsbackupRecipe: [String: String]
        /// A two-entry blocklist parsed into group `privacy`.
        var subscription: [String]
    }

    private func produce() throws -> Golden {
        let lsrules = try LSRulesImporter.import(
            try GoldenFile.input("LSRules", "everything.lsrules"), options: LSRulesImportOptions(groupID: "everything"))
        let backup = try LSBackup.import(
            try GoldenFile.input("LSBackup", "spec.lsbackup"), options: LSBackupImportOptions(now: GoldenConfiguration.exportDate))
        let rules = GoldenConfiguration.make().policy.rules
        let list = try BlocklistParser.parse(Data("ads.example\ntracker.example\n".utf8))
        return Golden(
            lsrulesImport: lsrules.rules.map(\.id),
            lsrulesRecipe: Dictionary(uniqueKeysWithValues: try rules.map { ($0.id, try LSRulesImporter.ruleID(for: $0, groupID: "mine")) }),
            lsbackupImport: backup.configuration.policy.rules.map(\.id),
            lsbackupRecipe: Dictionary(uniqueKeysWithValues: try rules.map { ($0.id, try LSBackupImporter.derivedID($0)) }),
            subscription: BlocklistParser.rules(from: list, groupID: "privacy").map(\.id))
    }
    private static func hex(_ digest: SHA256.Digest, bytes: Int) -> String { digest.prefix(bytes).map { String(format: "%02x", $0) }.joined() }
    private static func json(_ rule: Rule, dates: JSONEncoder.DateEncodingStrategy) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = dates
        return try encoder.encode(rule)
    }

    /// Pins invariants.md D12, D13, M08, M14 and M19: every generated ID equals its committed literal value.
    func testGeneratedIDsMatchTheGolden() throws {
        let produced = try produce()
        try GoldenFile.assertMatches(try GoldenFile.json(produced), Self.topic, "rule-ids.json")
        let golden = try JSONDecoder().decode(Golden.self, from: try GoldenFile.input(Self.topic, "rule-ids.json"))
        XCTAssertEqual(golden, produced)
        XCTAssertTrue(golden.lsrulesImport.allSatisfy { $0.hasPrefix("lsrules-") && $0.count == 8 + 32 })
        XCTAssertTrue(golden.subscription.allSatisfy { $0.hasPrefix("subscription-") && $0.count == 13 + 64 })
        XCTAssertTrue(golden.lsbackupImport.contains("user-chosen-id"), "a unique x-openconnection-id is kept")
        XCTAssertEqual(golden.lsbackupImport.filter { $0.hasPrefix("lsbackup-") }.count, golden.lsbackupImport.count - 1)
    }

    /// Pins invariants.md D12 and M14: `lsrules-` hashes the group ID, a NUL byte and the rule's JSON with `id` empty and
    /// `groupID` and `enabled` cleared, written with sorted keys and the default date strategy (seconds since 2001).
    func testLSRulesRecipe() throws {
        for rule in GoldenConfiguration.make().policy.rules {
            var canonical = rule
            canonical.id = ""
            canonical.groupID = nil
            canonical.enabled = nil
            var input = Data("mine".utf8)
            input.append(0)
            input.append(try Self.json(canonical, dates: .deferredToDate))
            XCTAssertEqual(try LSRulesImporter.ruleID(for: rule, groupID: "mine"), "lsrules-" + Self.hex(SHA256.hash(data: input), bytes: 16), rule.id)
        }
        let full = try XCTUnwrap(GoldenConfiguration.make().policy.rules.first { $0.id == "r-full" })
        var toggled = full
        toggled.enabled = false
        toggled.groupID = "elsewhere"
        toggled.id = "other"
        XCTAssertEqual(try LSRulesImporter.ruleID(for: toggled, groupID: "mine"), try LSRulesImporter.ruleID(for: full, groupID: "mine"))
        XCTAssertNotEqual(try LSRulesImporter.ruleID(for: full, groupID: "other"), try LSRulesImporter.ruleID(for: full, groupID: "mine"))
        XCTAssertTrue(String(decoding: try Self.json(full, dates: .deferredToDate), as: UTF8.self).contains(#""deadline":921692800"#))
    }

    /// Pins invariants.md D13 and M08: `lsbackup-` hashes the rule's JSON alone with `id` empty and `enabled` cleared (the group stays
    /// in), written with sorted keys and ISO 8601 dates, so it differs from the `lsrules-` recipe for the same rule.
    func testLSBackupRecipe() throws {
        for rule in GoldenConfiguration.make().policy.rules {
            var canonical = rule
            canonical.id = ""
            canonical.enabled = nil
            let expected = "lsbackup-" + Self.hex(SHA256.hash(data: try Self.json(canonical, dates: .iso8601)), bytes: 16)
            XCTAssertEqual(try LSBackupImporter.derivedID(rule), expected, rule.id)
        }
        let full = try XCTUnwrap(GoldenConfiguration.make().policy.rules.first { $0.id == "r-full" })
        var moved = full
        moved.groupID = "elsewhere"
        XCTAssertNotEqual(try LSBackupImporter.derivedID(moved), try LSBackupImporter.derivedID(full), "the group is part of the hash")
        var disabled = full
        disabled.enabled = false
        XCTAssertEqual(try LSBackupImporter.derivedID(disabled), try LSBackupImporter.derivedID(full), "the enabled state is not")
    }

    /// Pins invariants.md M19: `subscription-` is the full SHA-256 of the group ID, a NUL byte and the domain.
    func testSubscriptionRecipe() throws {
        let rules = BlocklistParser.rules(from: BlocklistParseResult(domains: ["ads.example"], rejectedLineNumbers: []), groupID: "privacy")
        XCTAssertEqual(rules.map(\.id), ["subscription-" + Self.hex(SHA256.hash(data: Data("privacy\u{0}ads.example".utf8)), bytes: 32)])
        XCTAssertEqual(rules.first?.groupID, "privacy")
        XCTAssertEqual(rules.first?.destination?.kind, .domain)
    }

    /// BUG-CORE-06: a failed encode is an error, not the hash of empty data that every rule would share.
    func testAFailedEncodeThrowsInsteadOfGivingEveryRuleTheSameID() throws {
        struct Unencodable: Error {}
        XCTAssertThrowsError(try RuleIdentity.id(prefix: "lsrules-", seed: Data("g".utf8)) { throw Unencodable() })
        XCTAssertThrowsError(try RuleIdentity.id(prefix: "lsbackup-") { throw Unencodable() })
        let first = try RuleIdentity.id(prefix: "x-") { Data("one".utf8) }
        let second = try RuleIdentity.id(prefix: "x-") { Data("two".utf8) }
        XCTAssertNotEqual(first, second)
    }
}
