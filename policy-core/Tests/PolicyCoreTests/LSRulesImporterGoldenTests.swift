import Foundation
import SharedTestSupport
import Testing
@testable import PolicyCore

/// `.lsrules` import and export against committed files: what a hand-written file becomes in the model (with its report),
/// and the exact bytes the exporter writes for it (CC-CORE-06: one golden per direction before the converters are merged).
struct LSRulesImporterGoldenTests {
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

    /// Pins invariants.md D32, M11, M12, M13 and M14: the import of `everything.lsrules` (rules, IDs, group and report) is the golden.
    @Test("the import of everything.lsrules matches the golden")
    func theImportOfEverythingLsrulesMatchesTheGolden() throws {
        let result = try importGolden("everything.lsrules", group: "everything")
        try GoldenFile.expectBytes(
            try GoldenJSON.data(Imported(group: result.group, rules: result.rules, report: result.report)), Self.topic, "everything.import.json")
        #expect(result.rules.count == 12 + 2 + 1 + 2)
        #expect(result.report.findings.contains { $0.path == "rules[10]" && $0.kind == .note }, "an incoming domain rule is kept with a note")
    }
}
