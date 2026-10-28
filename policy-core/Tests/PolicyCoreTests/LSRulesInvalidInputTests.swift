import Foundation
import XCTest
@testable import PolicyCore

final class LSRulesInvalidInputTests: XCTestCase {
    private func syntaxFails(_ text: String, _ note: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try LSRulesFixture.importText(text), note, file: file, line: line) { error in
            guard case LSRulesError.syntax = error else { return XCTFail("\(note): expected a syntax error, got \(error)", file: file, line: line) }
        }
    }

    func testStrictJSONGrammar() throws {
        syntaxFails("", "empty input")
        syntaxFails("{", "truncated")
        syntaxFails(#"{"rules": [],}"#, "trailing comma in object")
        syntaxFails(#"{"rules": [1,]}"#, "trailing comma in array")
        syntaxFails(#"{"rules": []} // c"#, "comment")
        syntaxFails("{'rules': []}", "single quotes")
        syntaxFails(#"{"rules": [], "rules": []}"#, "duplicate key")
        syntaxFails(#"{"rules": []} {}"#, "trailing content")
        syntaxFails(#"{"rules": NaN}"#, "NaN")
        syntaxFails(#"{"rules": 01}"#, "leading zero")
        syntaxFails(#"{"name": "a\qb", "rules": []}"#, "bad escape")
        syntaxFails("{\"name\": \"a\nb\", \"rules\": []}", "raw newline in string")
        syntaxFails(#"{"name": "\ud800", "rules": []}"#, "lone surrogate")
        syntaxFails(#"{"name": "\u0000", "rules": []}"#, "escaped NUL")
        syntaxFails(String(repeating: "[", count: 100) + String(repeating: "]", count: 100), "nesting")
        XCTAssertThrowsError(try LSRulesImporter.import(Data([0x7B, 0xFF, 0x7D]), options: LSRulesFixture.options()))
        XCTAssertThrowsError(try LSRulesImporter.import(Data(repeating: 0x20, count: StrictJSON.maximumBytes + 1), options: LSRulesFixture.options()))
        // Valid corner cases are accepted.
        XCTAssertEqual(
            try LSRulesFixture.importText("\u{FEFF}{\"name\": \"caf\\u00e9 \\ud83d\\ude00\", \"rules\": []}").group.name, "café 😀",
            "BOM, \\u escapes and surrogate pairs")
        XCTAssertEqual(try LSRulesFixture.importText("  \n{\"rules\":[]}\n ").rules.count, 0)
        // Error messages carry a line and column.
        XCTAssertThrowsError(try LSRulesFixture.importText("{\n  \"rules\": [,]\n}")) { XCTAssertTrue("\($0)".contains("line 2"), "\($0)") }
    }

    func testStructuralAndTypeErrors() {
        XCTAssertEqual(LSRulesFixture.issues("[]").map(\.path), [""])
        XCTAssertEqual(LSRulesFixture.issues("{}").count, 1, "needs rules or a denied-remote list")
        XCTAssertEqual(LSRulesFixture.issues(#"{"name": "x"}"#).count, 1)
        XCTAssertEqual(LSRulesFixture.issues(#"{"name": 1, "description": [], "rules": []}"#).map(\.path), ["name", "description"])
        XCTAssertEqual(LSRulesFixture.issues(#"{"rules": {}}"#).map(\.path), ["rules"])
        XCTAssertEqual(LSRulesFixture.issues(#"{"rules": ["x", 1]}"#).map(\.path), ["rules[0]", "rules[1]"])
        XCTAssertEqual(LSRulesFixture.issues(#"{"denied-remote-domains": "a.example"}"#).map(\.path), ["denied-remote-domains"])
        XCTAssertEqual(LSRulesFixture.issues(#"{"denied-remote-domains": [1]}"#).map(\.path), ["denied-remote-domains[0]"])
        XCTAssertEqual(LSRulesFixture.issues(#"{"denied-remote-hosts": [], "denied-remote-notes": 5}"#).map(\.path), ["denied-remote-notes"])
        XCTAssertNoThrow(try LSRulesFixture.importText(#"{"rules": []}"#), "an empty group is valid")
    }

    func testEveryProblemInOneFileIsListedWithItsPath() {
        let text = """
            {"name": "x", "rules": [
              {"remote": "any"},
              {"process": "any"},
              {"process": "any", "remote": "any", "remote-hosts": "a.example"},
              {"process": "relative/path", "remote": "any"},
              {"process": "any", "via": "any", "remote": "any"},
              {"process": "any", "remote": "everywhere"},
              {"process": "any", "remote": "any", "direction": "both"},
              {"process": "any", "remote": "any", "direction": "Incoming"},
              {"process": "any", "remote": "any", "action": "block"},
              {"process": "any", "remote": "any", "priority": "extra-high"},
              {"process": "any", "remote": "any", "priority": 1},
              {"process": "any", "remote": "any", "disabled": "true"},
              {"process": "any", "remote": "any", "disabled": 1},
              {"process": "any", "remote": "any", "ports": 443},
              {"process": "any", "remote": "any", "notes": null},
              {"process": ["any"], "remote": "any"},
              {"process": "/a/../b", "remote": "any"},
              {"process": "identifier.NOTEAMSLASH", "remote": "any"},
              {"process": "identifier.A/B/C", "remote": "any"},
              {"process": "identifier.A/B/simulator/extra", "remote": "any"},
              {"process": "any", "remote-hosts": [], "action": "allow"},
              {"process": "any", "remote-addresses": ["1.1.1.1"]}
            ]}
            """
        let issues = LSRulesFixture.issues(text)
        let paths = Set(issues.map(\.path))
        for expected in [
            "rules[0].process", "rules[1]", "rules[2]", "rules[3].process", "rules[4].via", "rules[5].remote", "rules[6].direction", "rules[7].direction",
            "rules[8].action", "rules[9].priority", "rules[10].priority", "rules[11].disabled", "rules[12].disabled", "rules[13].ports", "rules[14].notes",
            "rules[15].process", "rules[16].process", "rules[17].process", "rules[18].process", "rules[19].process", "rules[20].remote-hosts",
            "rules[21].remote-addresses"
        ] {
            XCTAssertTrue(paths.contains(expected), "missing issue at \(expected); got \(paths.sorted())")
        }
        XCTAssertEqual(issues.count, 22)
    }

    func testHostnameAndDomainValidation() throws {
        func hosts(_ json: String, key: String = "remote-hosts") -> [LSRulesIssue] {
            LSRulesFixture.issues(LSRulesFixture.file(rule: #""process": "any", "\#(key)": \#(json)"#))
        }
        XCTAssertTrue(hosts(#""Example.COM.""#).isEmpty)
        for bad in [
            "\"\"", "\"*.example.com\"", "\"exa mple.com\"", "\"1.2.3.4\"", "\"::1\"", "\"example..com\"", "\".example.com\"", "\"-a.example\"",
            "\"a-.example\"", "\"http://example.com\"", "\"example.com/path\"", "\"example.com:443\"", "\"a.example, b.example\"",
            "\"\(String(repeating: "a", count: 64)).example\"", "5", "null", "{}", "[\"ok.example\", 5]", "[]", "[\"\"]"
        ] {
            XCTAssertFalse(hosts(bad).isEmpty, bad)
            XCTAssertFalse(hosts(bad, key: "remote-domains").isEmpty, bad)
        }
        // Lists normalise: lowercase, one trailing dot dropped, sorted, repeats reported once.
        let result = try LSRulesFixture.importText(LSRulesFixture.file(rule: #""process": "any", "remote-domains": ["B.example.", "a.example", "b.EXAMPLE"]"#))
        XCTAssertEqual(result.rules[0].destination?.values, ["a.example", "b.example"])
        XCTAssertTrue(result.report.findings.contains { $0.kind == .duplicate })
        // Incoming hostname rules are accepted but flagged: they cannot match.
        let incoming = try LSRulesFixture.importText(LSRulesFixture.file(rule: #""process": "any", "remote-hosts": "a.example", "direction": "incoming""#))
        XCTAssertTrue(incoming.report.findings.contains { $0.kind == .note && $0.path == "rules[0]" })
    }

    func testRemoteMustBeExactlyOneKey() {
        XCTAssertFalse(LSRulesFixture.issues(LSRulesFixture.file(rule: #""process": "any""#)).isEmpty)
        for pair in [("remote", "remote-hosts"), ("remote-hosts", "remote-domains"), ("remote-domains", "remote-addresses"), ("remote", "remote-addresses")] {
            let value = { (key: String) in key == "remote" ? "\"any\"" : (key == "remote-addresses" ? "\"1.1.1.1\"" : "\"a.example\"") }
            XCTAssertFalse(
                LSRulesFixture.issues(LSRulesFixture.file(rule: #""process": "any", "\#(pair.0)": \#(value(pair.0)), "\#(pair.1)": \#(value(pair.1))"#))
                    .isEmpty, "\(pair)")
        }
    }

    func testUnknownKeysAreRejectedOrReportedNeverSilentlyDropped() throws {
        let text = #"{"name": "x", "version": 2, "rules": [{"process": "any", "remote": "any", "owner": "me", "created": 1}]}"#
        let issues = LSRulesFixture.issues(text)
        XCTAssertEqual(Set(issues.map(\.path)), ["version", "rules[0].owner", "rules[0].created"])
        XCTAssertTrue(issues.first { $0.path == "rules[0].owner" }?.message.contains("userID") == true)

        let lenient = try LSRulesFixture.importText(text, LSRulesFixture.options(unknown: .reportAndIgnore))
        XCTAssertEqual(lenient.rules.count, 1)
        XCTAssertEqual(lenient.report.unsupportedKeys, ["created", "owner", "version"])
        XCTAssertTrue(lenient.report.findings.allSatisfy { $0.kind == .unknownKey })
        XCTAssertTrue(lenient.report.hasLoss)
        XCTAssertThrowsError(try LSRulesFixture.importText(text, LSRulesFixture.options(unknown: .reportAndIgnore, failOnLoss: true))) {
            guard case LSRulesError.lossy(let findings) = $0 else { return XCTFail("\($0)") }
            XCTAssertEqual(findings.count, 3)
        }
    }

    func testBerkeleyPacketFilterIsReportedAndTheRuleIsSkippedNotApproximated() throws {
        let text =
            #"{"name": "x", "rules": [{"process": "/usr/bin/tcpdump", "remote": "bpf", "action": "deny"}, {"process": "any", "remote": "any", "#
            + #""action": "allow"}]}"#
        let result = try LSRulesFixture.importText(text)
        XCTAssertEqual(result.rules.count, 1)
        XCTAssertEqual(result.rules[0].action, .allow, "only the unrelated rule survives")
        XCTAssertEqual(result.report.sourceRuleCount, 2)
        XCTAssertEqual(result.report.importedRuleCount, 1)
        XCTAssertEqual(result.report.skippedRuleCount, 1)
        let finding = try XCTUnwrap(result.report.lossFindings.first)
        XCTAssertEqual(finding.kind, .unsupported)
        XCTAssertEqual(finding.path, "rules[0].remote")
        XCTAssertEqual(finding.key, "remote")
        XCTAssertTrue(finding.ruleSkipped)
        XCTAssertEqual(result.report.unsupportedKeys, ["remote"])
        XCTAssertThrowsError(try LSRulesFixture.importText(text, LSRulesFixture.options(failOnLoss: true)))
        // A skipped rule is still a structurally valid file.
        XCTAssertTrue(LSRulesImporter.validate(Data(text.utf8)).isValid)
        XCTAssertTrue(LSRulesImporter.validate(Data(text.utf8)).report?.hasLoss == true)
    }

    func testIdentityStringsFollowTheCodeIdentityPage() throws {
        for good in [
            "/Applications/Safari.app/Contents/MacOS/Safari", "identifier.MLZF7K7B5R/at.obdev.littlesnitch", "identifier.APPLE/com.apple.Safari",
            "identifier.APPLE/com.apple.Safari/simulator", "identifier.KEY/0123abcd", "identifier.ADHOC/0123abcd", "identifier.SHA256/0123abcd",
            "/path with spaces/App"
        ] {
            XCTAssertTrue(LSRulesFixture.issues(LSRulesFixture.file(rule: #""process": "\#(good)", "remote": "any""#)).isEmpty, good)
        }
        for bad in [
            "Safari", "~/bin/x", "/", "/bin/", "/bin//x", "/bin/./x", "/bin/../x", "identifier.", "identifier./x", "identifier.A/", "identifier.A/B/other",
            "identifier.A B/C", "id.A/B", "ANY", " any"
        ] {
            XCTAssertFalse(LSRulesFixture.issues(LSRulesFixture.file(rule: #""process": "\#(bad)", "remote": "any""#)).isEmpty, bad)
        }
    }

    func testRuleIDsAreContentDerivedAndDuplicatesAreDropped() throws {
        let one = #"{"process": "any", "remote-domains": "a.example", "action": "deny"}"#
        let a = try LSRulesFixture.importText(#"{"rules": [\#(one)]}"#, LSRulesFixture.options("g1"))
        let b = try LSRulesFixture.importText(#"{"name": "other name", "rules": [\#(one)]}"#, LSRulesFixture.options("g1"))
        let c = try LSRulesFixture.importText(#"{"rules": [\#(one)]}"#, LSRulesFixture.options("g2"))
        XCTAssertEqual(a.rules[0].id, b.rules[0].id, "group name is not part of the rule")
        XCTAssertNotEqual(a.rules[0].id, c.rules[0].id, "group ID is")
        let disabled = try LSRulesFixture.importText(
            #"{"rules": [{"process": "any", "remote-domains": "a.example", "action": "deny", "disabled": true}]}"#, LSRulesFixture.options("g1"))
        XCTAssertEqual(a.rules[0].id, disabled.rules[0].id, "toggling disabled keeps the identity")
        let changed = try LSRulesFixture.importText(
            #"{"rules": [{"process": "any", "remote-domains": "a.example", "action": "allow"}]}"#, LSRulesFixture.options("g1"))
        XCTAssertNotEqual(a.rules[0].id, changed.rules[0].id)
        let twice = try LSRulesFixture.importText(#"{"rules": [\#(one), \#(one)]}"#, LSRulesFixture.options("g1"))
        XCTAssertEqual(twice.rules.count, 1)
        XCTAssertEqual(twice.report.skippedRuleCount, 1)
        XCTAssertTrue(twice.report.findings.contains { $0.kind == .duplicate && $0.path == "rules[1]" })
        XCTAssertThrowsError(try LSRulesImporter.import(Data(one.utf8), options: LSRulesImportOptions(groupID: "")))
    }
}
