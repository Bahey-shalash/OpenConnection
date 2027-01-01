import Foundation
import Testing
@testable import PolicyCore

/// What `LSRulesImporter` refuses or reports: strict JSON, structure and types, every problem with its path, names, unknown keys and
/// rules the model cannot carry.
extension LSRulesImporterTests {
    private static func syntaxError(_ text: String) -> LSRulesError? {
        #expect(throws: LSRulesError.self) { try LSRulesFixture.importText(text) }
    }

    @Test(
        "text that is not strict JSON is a syntax error",
        arguments: [
            ("", "empty input"), ("{", "truncated"), (#"{"rules": [],}"#, "trailing comma in object"), (#"{"rules": [1,]}"#, "trailing comma in array"),
            (#"{"rules": []} // c"#, "comment"), ("{'rules': []}", "single quotes"), (#"{"rules": [], "rules": []}"#, "duplicate key"),
            (#"{"rules": []} {}"#, "trailing content"), (#"{"rules": NaN}"#, "NaN"), (#"{"rules": 01}"#, "leading zero"),
            (#"{"name": "a\qb", "rules": []}"#, "bad escape"), ("{\"name\": \"a\nb\", \"rules\": []}", "raw newline in string"),
            (#"{"name": "\ud800", "rules": []}"#, "lone surrogate"), (#"{"name": "\u0000", "rules": []}"#, "escaped NUL"),
            (String(repeating: "[", count: 100) + String(repeating: "]", count: 100), "nesting")
        ])
    func textThatIsNotStrictJSONIsASyntaxError(text: String, note: String) {
        let error = Self.syntaxError(text)
        guard case .syntax? = error else {
            Issue.record("\(note): expected a syntax error, got \(String(describing: error))")
            return
        }
    }

    @Test("bytes that are not UTF-8 and an input over the size limit are refused")
    func bytesThatAreNotUTF8AndAnInputOverTheSizeLimitAreRefused() {
        #expect(throws: (any Error).self) { try LSRulesImporter.import(Data([0x7B, 0xFF, 0x7D]), options: LSRulesFixture.options()) }
        #expect(throws: (any Error).self) {
            try LSRulesImporter.import(Data(repeating: 0x20, count: StrictJSON.maximumBytes + 1), options: LSRulesFixture.options())
        }
    }

    @Test("a BOM, escapes, surrogate pairs and surrounding blanks are accepted")
    func aBOMEscapesSurrogatePairsAndSurroundingBlanksAreAccepted() throws {
        #expect(
            try LSRulesFixture.importText("\u{FEFF}{\"name\": \"caf\\u00e9 \\ud83d\\ude00\", \"rules\": []}").group.name == "café 😀",
            "BOM, \\u escapes and surrogate pairs")
        #expect(try LSRulesFixture.importText("  \n{\"rules\":[]}\n ").rules.count == 0)
    }

    @Test("an error message carries its line")
    func errorMessageCarriesItsLine() {
        let error = #expect(throws: (any Error).self) { try LSRulesFixture.importText("{\n  \"rules\": [,]\n}") }
        #expect("\(String(describing: error))".contains("line 2"), "\(String(describing: error))")
    }

    @Test(
        "a structural or type error is reported at its path",
        arguments: [
            ("[]", [""]), (#"{"name": 1, "description": [], "rules": []}"#, ["name", "description"]), (#"{"rules": {}}"#, ["rules"]),
            (#"{"rules": ["x", 1]}"#, ["rules[0]", "rules[1]"]), (#"{"denied-remote-domains": "a.example"}"#, ["denied-remote-domains"]),
            (#"{"denied-remote-domains": [1]}"#, ["denied-remote-domains[0]"]),
            (#"{"denied-remote-hosts": [], "denied-remote-notes": 5}"#, ["denied-remote-notes"])
        ])
    func structuralOrTypeErrorIsReportedAtItsPath(text: String, paths: [String]) {
        #expect(LSRulesFixture.issues(text).map(\.path) == paths)
    }

    @Test("a file with neither rules nor a denied list is one problem", arguments: ["{}", #"{"name": "x"}"#])
    func fileWithNeitherRulesNorADeniedListIsOneProblem(text: String) {
        #expect(LSRulesFixture.issues(text).count == 1, "needs rules or a denied-remote list")
    }

    @Test("an empty group is valid")
    func emptyGroupIsValid() {
        #expect(throws: Never.self, "an empty group is valid") { try LSRulesFixture.importText(#"{"rules": []}"#) }
    }

    @Test("every problem in one file is listed with its path")
    func everyProblemInOneFileIsListedWithItsPath() {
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
            #expect(paths.contains(expected), "missing issue at \(expected); got \(paths.sorted())")
        }
        #expect(issues.count == 22)
    }

    private static func hosts(_ json: String, key: String = "remote-hosts") -> [LSRulesIssue] {
        LSRulesFixture.issues(LSRulesFixture.file(rule: #""process": "any", "\#(key)": \#(json)"#))
    }

    @Test("a plain host name is accepted")
    func plainHostNameIsAccepted() {
        #expect(Self.hosts(#""Example.COM.""#).isEmpty)
    }

    @Test(
        "a malformed host or domain value is reported",
        arguments: [
            "\"\"", "\"*.example.com\"", "\"exa mple.com\"", "\"1.2.3.4\"", "\"::1\"", "\"example..com\"", "\".example.com\"", "\"-a.example\"",
            "\"a-.example\"", "\"http://example.com\"", "\"example.com/path\"", "\"example.com:443\"", "\"a.example, b.example\"",
            "\"\(String(repeating: "a", count: 64)).example\"", "5", "null", "{}", "[\"ok.example\", 5]", "[]", "[\"\"]"
        ])
    func malformedHostOrDomainValueIsReported(bad: String) {
        #expect(!Self.hosts(bad).isEmpty, "as a host")
        #expect(!Self.hosts(bad, key: "remote-domains").isEmpty, "as a domain")
    }

    @Test("a list of domains is lowercased, sorted and freed of repeats, and an incoming host rule is flagged")
    func listOfDomainsIsLowercasedSortedAndFreedOfRepeatsAndAnIncomingHostRuleIsFlagged() throws {
        let result = try LSRulesFixture.importText(LSRulesFixture.file(rule: #""process": "any", "remote-domains": ["B.example.", "a.example", "b.EXAMPLE"]"#))
        #expect(result.rules[0].destination?.values == ["a.example", "b.example"])
        #expect(result.report.findings.contains { $0.kind == .duplicate })
        // Incoming hostname rules are accepted but flagged: they cannot match.
        let incoming = try LSRulesFixture.importText(LSRulesFixture.file(rule: #""process": "any", "remote-hosts": "a.example", "direction": "incoming""#))
        #expect(incoming.report.findings.contains { $0.kind == .note && $0.path == "rules[0]" })
    }

    @Test("a rule without any remote key is reported")
    func ruleWithoutAnyRemoteKeyIsReported() {
        #expect(!LSRulesFixture.issues(LSRulesFixture.file(rule: #""process": "any""#)).isEmpty)
    }

    @Test(
        "a rule with two remote keys is reported",
        arguments: [("remote", "remote-hosts"), ("remote-hosts", "remote-domains"), ("remote-domains", "remote-addresses"), ("remote", "remote-addresses")])
    func ruleWithTwoRemoteKeysIsReported(first: String, second: String) {
        let value = { (key: String) in key == "remote" ? "\"any\"" : (key == "remote-addresses" ? "\"1.1.1.1\"" : "\"a.example\"") }
        #expect(
            !LSRulesFixture.issues(LSRulesFixture.file(rule: #""process": "any", "\#(first)": \#(value(first)), "\#(second)": \#(value(second))"#))
                .isEmpty)
    }

    @Test("an unknown key is rejected or reported and never silently dropped")
    func unknownKeyIsRejectedOrReportedAndNeverSilentlyDropped() throws {
        let text = #"{"name": "x", "version": 2, "rules": [{"process": "any", "remote": "any", "owner": "me", "created": 1}]}"#
        let issues = LSRulesFixture.issues(text)
        #expect(Set(issues.map(\.path)) == ["version", "rules[0].owner", "rules[0].created"])
        #expect(issues.first { $0.path == "rules[0].owner" }?.message.contains("userID") == true)

        let lenient = try LSRulesFixture.importText(text, LSRulesFixture.options(unknown: .reportAndIgnore))
        #expect(lenient.rules.count == 1)
        #expect(lenient.report.unsupportedKeys == ["created", "owner", "version"])
        #expect(lenient.report.findings.allSatisfy { $0.kind == .unknownKey })
        #expect(lenient.report.hasLoss)
        let error = #expect(throws: LSRulesError.self) {
            try LSRulesFixture.importText(text, LSRulesFixture.options(unknown: .reportAndIgnore, failOnLoss: true))
        }
        guard case .lossy(let findings)? = error else {
            Issue.record("\(String(describing: error))")
            return
        }
        #expect(findings.count == 3)
    }

    @Test("a Berkeley packet filter is reported and the rule is skipped, not approximated")
    func berkeleyPacketFilterIsReportedAndTheRuleIsSkippedNotApproximated() throws {
        let text =
            #"{"name": "x", "rules": [{"process": "/usr/bin/tcpdump", "remote": "bpf", "action": "deny"}, {"process": "any", "remote": "any", "#
            + #""action": "allow"}]}"#
        let result = try LSRulesFixture.importText(text)
        #expect(result.rules.count == 1)
        #expect(result.rules[0].action == .allow, "only the unrelated rule survives")
        #expect(result.report.sourceRuleCount == 2)
        #expect(result.report.importedRuleCount == 1)
        #expect(result.report.skippedRuleCount == 1)
        let finding = try #require(result.report.lossFindings.first)
        #expect(finding.kind == .unsupported)
        #expect(finding.path == "rules[0].remote")
        #expect(finding.key == "remote")
        #expect(finding.ruleSkipped)
        #expect(result.report.unsupportedKeys == ["remote"])
        #expect(throws: (any Error).self) { try LSRulesFixture.importText(text, LSRulesFixture.options(failOnLoss: true)) }
        // A skipped rule is still a structurally valid file.
        #expect(LSRulesImporter.validate(Data(text.utf8)).isValid)
        #expect(LSRulesImporter.validate(Data(text.utf8)).report?.hasLoss == true)
    }

    @Test(
        "a process string that follows the code identity page is accepted",
        arguments: [
            "/Applications/Safari.app/Contents/MacOS/Safari", "identifier.MLZF7K7B5R/at.obdev.littlesnitch", "identifier.APPLE/com.apple.Safari",
            "identifier.APPLE/com.apple.Safari/simulator", "identifier.KEY/0123abcd", "identifier.ADHOC/0123abcd", "identifier.SHA256/0123abcd",
            "/path with spaces/App"
        ])
    func processStringThatFollowsTheCodeIdentityPageIsAccepted(good: String) {
        #expect(LSRulesFixture.issues(LSRulesFixture.file(rule: #""process": "\#(good)", "remote": "any""#)).isEmpty)
    }

    @Test(
        "a process string that departs from the code identity page is reported",
        arguments: [
            "Safari", "~/bin/x", "/", "/bin/", "/bin//x", "/bin/./x", "/bin/../x", "identifier.", "identifier./x", "identifier.A/", "identifier.A/B/other",
            "identifier.A B/C", "id.A/B", "ANY", " any"
        ])
    func processStringThatDepartsFromTheCodeIdentityPageIsReported(bad: String) {
        #expect(!LSRulesFixture.issues(LSRulesFixture.file(rule: #""process": "\#(bad)", "remote": "any""#)).isEmpty)
    }

    @Test("a rule that is listed switched off and switched on is on", arguments: [[true, false], [false, true]])
    func aRuleListedOffAndOnIsOn(disabled: [Bool]) throws {
        let rules = disabled.map { #"{"process": "any", "remote-domains": "a.example", "action": "deny", "disabled": \#($0)}"# }
        let result = try LSRulesFixture.importText(#"{"rules": [\#(rules.joined(separator: ","))]}"#, LSRulesFixture.options("g1"))
        #expect(result.rules.map { $0.enabled ?? true } == [true])
        #expect(result.report.skippedRuleCount == 1)
    }

    @Test("rule IDs are derived from content and duplicates are dropped")
    func ruleIDsAreDerivedFromContentAndDuplicatesAreDropped() throws {
        let one = #"{"process": "any", "remote-domains": "a.example", "action": "deny"}"#
        let a = try LSRulesFixture.importText(#"{"rules": [\#(one)]}"#, LSRulesFixture.options("g1"))
        let b = try LSRulesFixture.importText(#"{"name": "other name", "rules": [\#(one)]}"#, LSRulesFixture.options("g1"))
        let c = try LSRulesFixture.importText(#"{"rules": [\#(one)]}"#, LSRulesFixture.options("g2"))
        #expect(a.rules[0].id == b.rules[0].id, "group name is not part of the rule")
        #expect(a.rules[0].id != c.rules[0].id, "group ID is")
        let disabled = try LSRulesFixture.importText(
            #"{"rules": [{"process": "any", "remote-domains": "a.example", "action": "deny", "disabled": true}]}"#, LSRulesFixture.options("g1"))
        #expect(a.rules[0].id == disabled.rules[0].id, "toggling disabled keeps the identity")
        let changed = try LSRulesFixture.importText(
            #"{"rules": [{"process": "any", "remote-domains": "a.example", "action": "allow"}]}"#, LSRulesFixture.options("g1"))
        #expect(a.rules[0].id != changed.rules[0].id)
        let twice = try LSRulesFixture.importText(#"{"rules": [\#(one), \#(one)]}"#, LSRulesFixture.options("g1"))
        #expect(twice.rules.count == 1)
        #expect(twice.report.skippedRuleCount == 1)
        #expect(twice.report.findings.contains { $0.kind == .duplicate && $0.path == "rules[1]" })
        #expect(throws: (any Error).self) { try LSRulesImporter.import(Data(one.utf8), options: LSRulesImportOptions(groupID: "")) }
    }
}
