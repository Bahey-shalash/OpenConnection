import Foundation
import XCTest
@testable import PolicyCore

final class LSRulesCLITests: XCTestCase {
    private var directory: URL!
    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("lsrules-cli-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

    private func write(_ name: String, _ text: String) throws -> String {
        let url = directory.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url.path
    }
    private func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }
    private let good = #"{"name": "CLI", "rules": [{"process": "any", "remote-domains": "a.example", "action": "deny"}]}"#

    func testValidateExitCodes() throws {
        let valid = try write("good.lsrules", good)
        var result = LSRulesCLI.run(arguments: ["validate", valid])
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(text(result.standardOutput), "valid\n")

        let broken = try write("bad.lsrules", #"{"rules": [{"process": "any"}, {"process": "x", "remote": "any"}]}"#)
        result = LSRulesCLI.run(arguments: ["validate", broken])
        XCTAssertEqual(result.exitCode, 1)
        XCTAssertTrue(result.standardError.contains("rules[0]"))
        XCTAssertTrue(result.standardError.contains("rules[1].process"), result.standardError)

        let syntax = try write("syntax.lsrules", "{")
        XCTAssertEqual(LSRulesCLI.run(arguments: ["validate", syntax]).exitCode, 1)
        XCTAssertEqual(LSRulesCLI.run(arguments: ["validate", directory.appendingPathComponent("missing").path]).exitCode, 1)

        let bpf = try write("bpf.lsrules", #"{"rules": [{"process": "any", "remote": "bpf"}]}"#)
        result = LSRulesCLI.run(arguments: ["validate", bpf])
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertTrue(result.standardError.contains("unsupported"), result.standardError)
        XCTAssertEqual(LSRulesCLI.run(arguments: ["validate", bpf, "--strict"]).exitCode, 1)

        let unknown = try write("unknown.lsrules", #"{"rules": [], "owner": "me"}"#)
        XCTAssertEqual(LSRulesCLI.run(arguments: ["validate", unknown]).exitCode, 1)
        XCTAssertEqual(LSRulesCLI.run(arguments: ["validate", unknown, "--allow-unknown"]).exitCode, 0)
        XCTAssertEqual(LSRulesCLI.run(arguments: ["validate", unknown, "--allow-unknown", "--strict"]).exitCode, 1)
    }

    func testImportThenExportRoundTripsThroughFiles() throws {
        let source = try write("in.lsrules", LSRulesRoundTripTests.everything)
        let policyPath = directory.appendingPathComponent("policy.json").path
        let reportPath = directory.appendingPathComponent("report.json").path
        var result = LSRulesCLI.run(arguments: ["import", source, "--group", "everything", "--output", policyPath, "--report", reportPath])
        XCTAssertEqual(result.exitCode, 0, result.standardError)
        XCTAssertTrue(result.standardError.contains("imported 15 of 15"), result.standardError)
        let report = try JSONDecoder().decode(LSRulesImportReport.self, from: Data(contentsOf: URL(fileURLWithPath: reportPath)))
        XCTAssertEqual(report.importedRuleCount, 15)
        XCTAssertFalse(report.hasLoss)

        let exportPath = directory.appendingPathComponent("out.lsrules").path
        result = LSRulesCLI.run(arguments: ["export", "--policy", policyPath, "--group", "everything", "--output", exportPath])
        XCTAssertEqual(result.exitCode, 0, result.standardError)
        let again = try LSRulesFixture.importText(String(contentsOfFile: exportPath, encoding: .utf8), LSRulesFixture.options("everything"))
        let original = try LSRulesFixture.importText(LSRulesRoundTripTests.everything, LSRulesFixture.options("everything"))
        XCTAssertEqual(original.rules.map(LSRulesFixture.canonical), again.rules.map(LSRulesFixture.canonical))

        // Standard output carries the policy / the file when no --output is given.
        result = LSRulesCLI.run(arguments: ["export", "--policy", policyPath, "--group", "everything", "--strict"])
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertTrue(text(result.standardOutput).hasPrefix("{"))
    }

    func testImportStrategiesAgainstAnExistingPolicy() throws {
        let source = try write("in.lsrules", good)
        var existing = Rule(id: "old", action: .deny, destination: Destination(.domain, "a.example"))
        existing.direction = .outgoing
        existing.enabled = false
        existing.groupID = "g"
        existing.priority = 0
        existing.notes = nil
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let policyPath = try write("policy.json", text(try encoder.encode(Policy(rules: [existing], groups: [RuleGroup(id: "g")]))))
        for (strategy, expectedDisabled) in [("retain-existing", true), ("prefer-imported", false), ("replace-group", false)] {
            let result = LSRulesCLI.run(arguments: ["import", source, "--group", "g", "--policy", policyPath, "--strategy", strategy])
            XCTAssertEqual(result.exitCode, 0, result.standardError)
            let policy = try JSONDecoder().decode(Policy.self, from: result.standardOutput)
            XCTAssertEqual(policy.rules.count, 1, strategy)
            XCTAssertEqual(policy.rules[0].enabled == false, expectedDisabled, strategy)
        }
        // A wrapper object with a "policy" member (the evaluator's input format) is accepted too.
        let wrapped = try write("wrapped.json", #"{"policy": \#(text(try encoder.encode(Policy(rules: [], groups: [RuleGroup(id: "g")])))), "flows": []}"#)
        XCTAssertEqual(LSRulesCLI.run(arguments: ["import", source, "--group", "g", "--policy", wrapped]).exitCode, 0)
    }

    func testBlocklistAndStrictOptionsOnImport() throws {
        let source = try write("bl.lsrules", #"{"denied-remote-domains": ["a.example"]}"#)
        let result = LSRulesCLI.run(arguments: ["import", source, "--group", "bl", "--blocklist"])
        XCTAssertEqual(result.exitCode, 0, result.standardError)
        let policy = try JSONDecoder().decode(Policy.self, from: result.standardOutput)
        XCTAssertEqual(policy.groups?.first?.isBlocklist, true)
        let bpf = try write("bpf.lsrules", #"{"rules": [{"process": "any", "remote": "bpf"}]}"#)
        XCTAssertEqual(LSRulesCLI.run(arguments: ["import", bpf, "--group", "g", "--strict"]).exitCode, 1)
        XCTAssertEqual(LSRulesCLI.run(arguments: ["import", bpf, "--group", "g"]).exitCode, 0)
    }

    func testExportStrictAndSplitOptions() throws {
        var rule = Rule(id: "r", action: .deny, destination: Destination(.ip, "203.0.113.5"))
        rule.groupID = "g"
        let encoder = JSONEncoder()
        let policyPath = try write("p.json", text(try encoder.encode(Policy(rules: [rule], groups: [RuleGroup(id: "g", name: "G")]))))
        var result = LSRulesCLI.run(arguments: ["export", "--policy", policyPath, "--group", "g"])
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertTrue(result.standardError.contains("1 omitted"), result.standardError)
        XCTAssertEqual(LSRulesCLI.run(arguments: ["export", "--policy", policyPath, "--group", "g", "--strict"]).exitCode, 1)
        result = LSRulesCLI.run(arguments: ["export", "--policy", policyPath, "--group", "g", "--split-any-direction"])
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertTrue(text(result.standardOutput).contains("\"incoming\""))
        XCTAssertEqual(LSRulesCLI.run(arguments: ["export", "--policy", policyPath, "--group", "nope"]).exitCode, 1)
    }

    func testUsageErrors() throws {
        for arguments in [
            [], ["bogus"], ["validate"], ["validate", "a", "b"], ["validate", "--nope", "x"], ["import", "f"], ["import", "f", "--group"],
            ["import", "f", "--group", "g", "--strategy", "merge"], ["export"], ["export", "--policy", "p"], ["export", "x", "--policy", "p", "--group", "g"],
            ["export", "--policy", "p", "--group", "g", "--short-form", "--no-short-form"]
        ] {
            XCTAssertEqual(LSRulesCLI.run(arguments: arguments).exitCode, 2, "\(arguments)")
        }
        XCTAssertTrue(LSRulesCLI.run(arguments: ["bogus"]).standardError.contains("Usage"))
    }

    func testLargeBlocklistImportsInReasonableTime() throws {
        let entries = (0..<20_000).map { "\"host\($0).tracker.example\"" }.joined(separator: ",")
        let start = Date()
        let result = try LSRulesFixture.importText(#"{"denied-remote-domains": [\#(entries)]}"#, LSRulesFixture.options("big", blocklist: true))
        XCTAssertEqual(result.rules.count, 20_000)
        XCTAssertLessThan(Date().timeIntervalSince(start), 20, "import cost should stay roughly linear")
        let exported = try LSRulesExporter.export(Policy(rules: result.rules, groups: [result.group]), groupID: "big")
        XCTAssertEqual(exported.document.deniedDomains.count, 20_000)
    }
}
