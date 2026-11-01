import Foundation
import SharedTestSupport
import Testing
@testable import PolicyCore

/// `.lsrules` import and export against committed files: what a hand-written file becomes in the model (with its report),
/// and the exact bytes the exporter writes for it (CC-CORE-06: one golden per direction before the converters are merged).
struct LSRulesExporterGoldenTests {
    private static let topic = "LSRules"

    private struct Imported: Codable {
        var group: RuleGroup
        var rules: [Rule]
        var report: LSRulesImportReport
    }
    private func importGolden(_ name: String, group: String, blocklist: Bool = false) throws -> LSRulesImportResult {
        try LSRulesImporter.import(GoldenFile.read(Self.topic, name), options: LSRulesImportOptions(groupID: group, asBlocklistGroup: blocklist))
    }
    private func canonical(_ rules: [Rule]) throws -> Data { try GoldenJSON.data(rules) }

    /// Pins invariants.md D32 and M15: the export of the imported `everything.lsrules` is the golden byte for byte, ends with a
    /// newline, and reads back to the same rules (same IDs, same order).
    @Test("the export of everything.lsrules matches the golden and reads back to the same rules")
    func theExportOfEverythingLsrulesMatchesTheGoldenAndReadsBackToTheSameRules() throws {
        let imported = try importGolden("everything.lsrules", group: "everything")
        let exported = try LSRulesExporter.export(Policy(rules: imported.rules, groups: [imported.group]), groupID: "everything")
        try GoldenFile.expectBytes(exported.data, Self.topic, "everything.export.lsrules")
        try GoldenFile.expectBytes(try GoldenJSON.data(exported.report), Self.topic, "everything.export-report.json")
        #expect(exported.data.last == UInt8(ascii: "\n"))

        let reread = try importGolden("everything.export.lsrules", group: "everything")
        #expect(try canonical(reread.rules) == canonical(imported.rules), "the committed export imports to the same rules")
        let again = try LSRulesExporter.export(Policy(rules: reread.rules, groups: [reread.group]), groupID: "everything")
        #expect(try again.data == GoldenFile.read(Self.topic, "everything.export.lsrules"), "the export is a fixed point")
    }

    /// Pins invariants.md D32, M13 and M15: a published blocklist imports as a blocklist group and exports in the short form.
    @Test("a blocklist imports as a blocklist group and exports in the short form of the golden")
    func aBlocklistImportsAsABlocklistGroupAndExportsInTheShortFormOfTheGolden() throws {
        let imported = try importGolden("blocklist.lsrules", group: "trackers", blocklist: true)
        #expect(imported.group.isBlocklist)
        #expect(imported.rules.allSatisfy { $0.direction == nil && $0.action == .deny }, "blocklist entries carry no direction")
        #expect(imported.report.findings.contains { $0.kind == .duplicate }, "the repeated tracker.example is folded")
        try GoldenFile.expectBytes(
            try GoldenJSON.data(Imported(group: imported.group, rules: imported.rules, report: imported.report)), Self.topic, "blocklist.import.json")
        let exported = try LSRulesExporter.export(Policy(rules: imported.rules, groups: [imported.group]), groupID: "trackers")
        try GoldenFile.expectBytes(exported.data, Self.topic, "blocklist.export.lsrules")
        #expect(exported.document.rules.isEmpty, "every entry folds into denied-remote-*")
        let reread = try importGolden("blocklist.export.lsrules", group: "trackers", blocklist: true)
        #expect(try canonical(reread.rules) == canonical(imported.rules))
    }

    /// Pins invariants.md D32: the writer's top-level and rule key order, read from the committed exports.
    @Test("the writer keeps the documented key order")
    func theWriterKeepsTheDocumentedKeyOrder() throws {
        func assertOrder(_ keys: [String], in name: String) throws {
            let text = String(decoding: try GoldenFile.read(Self.topic, name), as: UTF8.self)
            var last = text.startIndex
            for key in keys {
                guard let range = text.range(of: "\n  \"\(key)\"", range: last..<text.endIndex) else {
                    Issue.record("\(name): \(key) missing or out of order")
                    return
                }
                last = range.upperBound
            }
        }
        try assertOrder(["name", "description", "rules"], in: "everything.export.lsrules")
        try assertOrder(
            ["name", "description", "denied-remote-domains", "denied-remote-hosts", "denied-remote-addresses", "denied-remote-notes"],
            in: "blocklist.export.lsrules")
        let text = String(decoding: try GoldenFile.read(Self.topic, "everything.export.lsrules"), as: UTF8.self)
        let rulesKey = try #require(text.range(of: "\"rules\""))
        let firstRule = try #require(text.range(of: "{", range: rulesKey.upperBound..<text.endIndex))
        let ruleText = String(text[firstRule.lowerBound..<(text[firstRule.lowerBound...].firstIndex(of: "}") ?? text.endIndex)])
        let order = ["process", "via", "remote-hosts", "direction", "action", "priority", "ports", "protocol", "notes"]
        let positions = order.compactMap { ruleText.range(of: "\"\($0)\"")?.lowerBound }
        #expect(positions.count == order.count, "\(ruleText)")
        #expect(positions == positions.sorted(), "rule keys in the writer's fixed order: \(ruleText)")
    }
}
