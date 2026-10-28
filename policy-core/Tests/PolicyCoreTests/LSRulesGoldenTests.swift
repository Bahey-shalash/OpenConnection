import Foundation
import XCTest
@testable import PolicyCore

/// `.lsrules` import and export against committed files: what a hand-written file becomes in the model (with its report),
/// and the exact bytes the exporter writes for it (CC-CORE-06: one golden per direction before the converters are merged).
final class LSRulesGoldenTests: XCTestCase {
    private static let topic = "LSRules"

    private struct Imported: Codable {
        var group: RuleGroup
        var rules: [Rule]
        var report: LSRulesImportReport
    }
    private func importGolden(_ name: String, group: String, blocklist: Bool = false) throws -> LSRulesImportResult {
        try LSRulesImporter.import(GoldenFile.input(Self.topic, name), options: LSRulesImportOptions(groupID: group, asBlocklistGroup: blocklist))
    }
    private func canonical(_ rules: [Rule]) throws -> Data { try GoldenFile.json(rules) }

    /// Pins invariants.md D32, M11, M12, M13 and M14: the import of `everything.lsrules` (rules, IDs, group and report) is the golden.
    func testEverythingImportMatchesTheGolden() throws {
        let result = try importGolden("everything.lsrules", group: "everything")
        try GoldenFile.assertMatches(
            try GoldenFile.json(Imported(group: result.group, rules: result.rules, report: result.report)), Self.topic, "everything.import.json")
        XCTAssertEqual(result.rules.count, 12 + 2 + 1 + 2)
        XCTAssertTrue(result.report.findings.contains { $0.path == "rules[10]" && $0.kind == .note }, "an incoming domain rule is kept with a note")
    }

    /// Pins invariants.md D32 and M15: the export of the imported `everything.lsrules` is the golden byte for byte, ends with a
    /// newline, and reads back to the same rules (same IDs, same order).
    func testEverythingExportMatchesTheGoldenAndReadsBack() throws {
        let imported = try importGolden("everything.lsrules", group: "everything")
        let exported = try LSRulesExporter.export(Policy(rules: imported.rules, groups: [imported.group]), groupID: "everything")
        try GoldenFile.assertMatches(exported.data, Self.topic, "everything.export.lsrules")
        try GoldenFile.assertMatches(try GoldenFile.json(exported.report), Self.topic, "everything.export-report.json")
        XCTAssertEqual(exported.data.last, UInt8(ascii: "\n"))

        let reread = try importGolden("everything.export.lsrules", group: "everything")
        XCTAssertEqual(try canonical(reread.rules), try canonical(imported.rules), "the committed export imports to the same rules")
        let again = try LSRulesExporter.export(Policy(rules: reread.rules, groups: [reread.group]), groupID: "everything")
        XCTAssertEqual(again.data, try GoldenFile.input(Self.topic, "everything.export.lsrules"), "the export is a fixed point")
    }

    /// Pins invariants.md D32, M13 and M15: a published blocklist imports as a blocklist group and exports in the short form.
    func testBlocklistShortFormMatchesTheGoldenBothWays() throws {
        let imported = try importGolden("blocklist.lsrules", group: "trackers", blocklist: true)
        XCTAssertTrue(imported.group.isBlocklist)
        XCTAssertTrue(imported.rules.allSatisfy { $0.direction == nil && $0.action == .deny }, "blocklist entries carry no direction")
        XCTAssertTrue(imported.report.findings.contains { $0.kind == .duplicate }, "the repeated tracker.example is folded")
        try GoldenFile.assertMatches(
            try GoldenFile.json(Imported(group: imported.group, rules: imported.rules, report: imported.report)), Self.topic, "blocklist.import.json")
        let exported = try LSRulesExporter.export(Policy(rules: imported.rules, groups: [imported.group]), groupID: "trackers")
        try GoldenFile.assertMatches(exported.data, Self.topic, "blocklist.export.lsrules")
        XCTAssertTrue(exported.document.rules.isEmpty, "every entry folds into denied-remote-*")
        let reread = try importGolden("blocklist.export.lsrules", group: "trackers", blocklist: true)
        XCTAssertEqual(try canonical(reread.rules), try canonical(imported.rules))
    }

    /// Pins invariants.md D32: the writer's top-level and rule key order, read from the committed exports.
    func testWriterKeyOrderInTheGolden() throws {
        func assertOrder(_ keys: [String], in name: String) throws {
            let text = String(decoding: try GoldenFile.input(Self.topic, name), as: UTF8.self)
            var last = text.startIndex
            for key in keys {
                guard let range = text.range(of: "\n  \"\(key)\"", range: last..<text.endIndex) else {
                    return XCTFail("\(name): \(key) missing or out of order")
                }
                last = range.upperBound
            }
        }
        try assertOrder(["name", "description", "rules"], in: "everything.export.lsrules")
        try assertOrder(
            ["name", "description", "denied-remote-domains", "denied-remote-hosts", "denied-remote-addresses", "denied-remote-notes"],
            in: "blocklist.export.lsrules")
        let text = String(decoding: try GoldenFile.input(Self.topic, "everything.export.lsrules"), as: UTF8.self)
        let firstRule = try XCTUnwrap(text.range(of: "{", range: try XCTUnwrap(text.range(of: "\"rules\"")).upperBound..<text.endIndex))
        let ruleText = String(text[firstRule.lowerBound..<(text[firstRule.lowerBound...].firstIndex(of: "}") ?? text.endIndex)])
        let order = ["process", "via", "remote-hosts", "direction", "action", "priority", "ports", "protocol", "notes"]
        let positions = order.compactMap { ruleText.range(of: "\"\($0)\"")?.lowerBound }
        XCTAssertEqual(positions.count, order.count, ruleText)
        XCTAssertEqual(positions, positions.sorted(), "rule keys in the writer's fixed order: \(ruleText)")
    }
}
