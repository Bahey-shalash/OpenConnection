import Foundation
import XCTest
@testable import PolicyCore

final class LSRulesExporterTests: XCTestCase {
    private func policy(_ rules: [Rule], block: Bool = false) -> Policy {
        var rules = rules
        for index in rules.indices { rules[index].groupID = "g" }
        return Policy(rules: rules, groups: [RuleGroup(id: "g", isBlocklist: block, name: "Hand made")])
    }
    private func rule(
        _ id: String, _ action: Action = .deny, _ destination: Destination? = Destination(.domain, "example.com"), configure: (inout Rule) -> Void = { _ in }
    ) -> Rule {
        var rule = Rule(id: id, action: action, destination: destination)
        rule.direction = .outgoing
        configure(&rule)
        return rule
    }

    func testModelFieldsWithoutAKeyOmitTheRuleAndSayWhy() throws {
        let result = try LSRulesExporter.export(
            policy([
                rule("owner") { $0.userID = 501 },
                rule("profile") { $0.profileID = "p" },
                rule("temporary") { $0.lifetime = Lifetime(.once) },
                rule("trusted") { $0.process = IdentityPattern(requireTrustedSignature: true) },
                rule("mixed-identity") { $0.process = IdentityPattern(path: "/bin/x", teamIdentifier: "T") },
                rule("any-direction") { $0.direction = nil },
                rule("negative") { $0.priority = -1 },
                rule("baseline") { $0.requiresLocalIdentityBaseline = true },
                rule("fine")
            ]), groupID: "g")
        // The profile rule needs a known profile for PolicyEngine? Profiles live in Configuration, so the engine accepts it.
        XCTAssertEqual(result.report.exportedRuleCount, 1)
        XCTAssertEqual(result.report.omittedRuleCount, 8)
        XCTAssertEqual(
            Set(result.report.findings.filter { $0.kind == .omittedRule }.compactMap(\.key)),
            ["userID", "profileID", "lifetime", "process", "direction", "priority", "requiresLocalIdentityBaseline"])
        XCTAssertTrue(result.report.findings.allSatisfy { !$0.message.isEmpty })
        XCTAssertEqual(result.document.rules.count, 1)
        XCTAssertThrowsError(
            try LSRulesExporter.export(policy([rule("owner") { $0.userID = 501 }]), groupID: "g", options: LSRulesExportOptions(failOnLoss: true)))
    }

    func testPresentationFlagsAndLargePrioritiesAreDroppedWithAReportButTheRuleStays() throws {
        let result = try LSRulesExporter.export(
            policy([
                rule("flags") {
                    $0.hideFromMonitor = true
                    $0.notify = true
                    $0.playSound = true
                    $0.priority = 7
                }
            ]), groupID: "g")
        XCTAssertEqual(result.report.exportedRuleCount, 1)
        XCTAssertEqual(Set(result.report.lossFindings.compactMap(\.key)), ["hideFromMonitor", "notify", "playSound", "priority"])
        XCTAssertTrue(result.report.lossFindings.allSatisfy { $0.kind == .lossy })
        XCTAssertEqual(result.document.rules[0].priority, .high)
    }

    func testSplitAnyDirectionWritesBothDirectionsOrOnlyOutgoingForNames() throws {
        let rules = [rule("ip", .deny, Destination(.ip, "203.0.113.5")) { $0.direction = nil }, rule("name") { $0.direction = nil }]
        let split = try LSRulesExporter.export(policy(rules), groupID: "g", options: LSRulesExportOptions(splitAnyDirection: true))
        XCTAssertEqual(split.document.rules.map(\.direction), [.incoming, .outgoing, .outgoing])
        XCTAssertEqual(split.report.exportedRuleCount, 3)
        XCTAssertFalse(split.report.hasLoss)
        let none = try LSRulesExporter.export(policy(rules), groupID: "g")
        XCTAssertEqual(none.document.rules.count, 0)
        XCTAssertEqual(none.report.omittedRuleCount, 2)
    }

    func testIdentityPatternsExportAsPathsOrCodeIDs() throws {
        let result = try LSRulesExporter.export(
            policy([
                rule("path") { $0.process = IdentityPattern(path: "/bin/x") },
                rule("pair") { $0.process = IdentityPattern(codeIdentifier: "com.example.app", teamIdentifier: "ABCDE12345") },
                rule("property") {
                    $0.process = IdentityPattern()
                    $0.process?.identifyingProperty = "identifier.APPLE/com.apple.Safari/simulator"
                },
                rule("via") { $0.helper = IdentityPattern(path: "/sbin/ping") },
                rule("relative") { $0.process = IdentityPattern(path: "bin/x") },
                rule("conflict") {
                    $0.process = IdentityPattern(path: "/other")
                    $0.process?.identifyingProperty = "/bin/x"
                }
            ]), groupID: "g")
        XCTAssertEqual(
            result.document.rules.map(\.process),
            [.identifier("/bin/x"), .identifier("identifier.ABCDE12345/com.example.app"), .identifier("identifier.APPLE/com.apple.Safari/simulator"), .any])
        XCTAssertEqual(result.document.rules[3].via, "/sbin/ping")
        XCTAssertEqual(result.report.omittedRuleCount, 2)
    }

    func testDestinationsAreWrittenInDocumentedSyntax() throws {
        let result = try LSRulesExporter.export(
            policy([
                rule("cidr", .deny, Destination(.cidr, "10.1.0.0/16")),
                rule("v6", .deny, Destination(.cidr, "2001:db8::/48")),
                rule("host", .allow, Destination(.host, "API.Example.com.")),
                rule("any", .ask, nil),
                rule("net", .allow, Destination(.localNetwork)),
                rule("ports", .allow, Destination(.multicast)) {
                    $0.ports = [PortRange(443), PortRange(80), PortRange(81, 90)]
                    $0.transport = .udp
                    $0.enabled = false
                }
            ]), groupID: "g")
        let text = String(decoding: result.data, as: UTF8.self)
        XCTAssertTrue(text.contains("10.1.0.0-10.1.255.255"))
        XCTAssertTrue(text.contains("2001:db8::-2001:db8:0:ffff:ffff:ffff:ffff:ffff"))
        XCTAssertTrue(text.contains("\"api.example.com\""))
        XCTAssertTrue(text.contains("\"remote\": \"local-net\""))
        XCTAssertTrue(text.contains("\"remote\": \"any\""))
        XCTAssertTrue(text.contains("\"ports\": \"80-90, 443\""))
        XCTAssertTrue(text.contains("\"protocol\": \"udp\""))
        XCTAssertTrue(text.contains("\"disabled\": true"))
        XCTAssertEqual(result.report.findings.filter { $0.kind == .normalized }.count, 2, "both CIDR blocks are reported as rewritten")
        XCTAssertFalse(result.report.hasLoss)
    }

    func testGroupSelectionNamingAndInvalidInput() throws {
        let other = { () -> Rule in
            var r = Rule(id: "other", action: .allow)
            r.groupID = "h"
            return r
        }()
        let mixed = Policy(rules: [other] + policy([rule("a")]).rules, groups: [RuleGroup(id: "g"), RuleGroup(id: "h")])
        let exported = try LSRulesExporter.export(mixed, groupID: "g")
        XCTAssertEqual(exported.document.rules.count, 1)
        XCTAssertEqual(exported.document.name, "g")
        XCTAssertTrue(exported.report.findings.contains { $0.kind == .note && $0.key == "name" })
        XCTAssertThrowsError(try LSRulesExporter.export(mixed, groupID: "missing"))
        var bad = rule("bad")
        bad.priority = Int.max
        bad.groupID = "g"
        XCTAssertThrowsError(try LSRulesExporter.export(Policy(rules: [bad], groups: [RuleGroup(id: "g")]), groupID: "g"))
        // The output re-imports cleanly.
        XCTAssertNoThrow(try LSRulesImporter.import(exported.data, options: LSRulesFixture.options("g")))
    }

    func testBlocklistGroupWithPartialNotesFoldsConsistentEntriesOnly() throws {
        let rules = [
            rule("a", .deny, Destination(.domain, "a.example")) {
                $0.direction = nil
                $0.notes = "n a.example"
            },
            rule("b", .deny, Destination(.domain, "b.example")) {
                $0.direction = nil
                $0.notes = "n b.example"
            },
            rule("c", .deny, Destination(.domain, "c.example")) {
                $0.direction = nil
                $0.notes = "different"
            },
            rule("d", .deny, Destination(.host, "d.example")) { $0.direction = nil }
        ]
        let result = try LSRulesExporter.export(policy(rules, block: true), groupID: "g")
        XCTAssertEqual(result.document.deniedNotes, "n %REMOTE%")
        XCTAssertEqual(result.document.deniedDomains, ["a.example", "b.example"])
        XCTAssertEqual(result.document.rules.count, 2, "entries whose notes do not fit the template stay as explicit rules")
        XCTAssertTrue(result.report.findings.contains { $0.kind == .note && $0.key == "direction" })
    }

    /// Pins invariants.md K13 and M15 (BUG-CORE-03): a notify, sound, hide or BPF rule is left out of the file with a
    /// finding; it never becomes an ordinary allow rule.
    func testPresentationAndBPFRulesAreNeverWrittenAsAllowRules() throws {
        let process = IdentityPattern(path: "/Applications/Notified.app/Contents/MacOS/Notified")
        let rules = [
            rule("notify", .allow) {
                $0.presentation = .notify
                $0.process = process
            },
            rule("sound", .allow) { $0.presentation = .playSound },
            rule("hide", .allow) { $0.presentation = .hideFromMonitor },
            rule("bpf", .allow) { $0.bpfTarget = true }
        ]
        let result = try LSRulesExporter.export(policy(rules), groupID: "g")
        XCTAssertTrue(result.document.rules.isEmpty, "no rule of these roles may reach the file: \(result.document.rules)")
        XCTAssertEqual(result.report.omittedRuleCount, 4)
        XCTAssertEqual(Set(result.report.findings.filter { $0.kind == .omittedRule }.map(\.path)), ["rule notify", "rule sound", "rule hide", "rule bpf"])
    }

    /// Pins invariants.md K13 through the path the defect report traces: a backup's notify rule exported to `.lsrules`.
    func testABackupNotifyRuleExportedToLSRulesGivesNoAllowRule() throws {
        let backup = """
            {"bundleVersion": 8015, "groups": {"g": {"userProvidedName": "G", "isActive": true}}, "rules": [
              {"action": "notify", "owner": 1, "process": "/Applications/Notified.app/Contents/MacOS/Notified", "remote-domains": ["example.com"], "group": "g"}
            ]}
            """
        let imported = try LSBackup.import(Data(backup.utf8), options: LSBackupImportOptions(now: Date()))
        XCTAssertEqual(imported.configuration.policy.rules.first?.presentation, .notify)
        let exported = try LSRulesExporter.export(imported.configuration.policy, groupID: "g")
        XCTAssertFalse(exported.document.rules.contains { $0.action == .allow }, "\(exported.document.rules)")
        XCTAssertTrue(exported.report.findings.contains { $0.kind == .omittedRule })
    }

    /// Pins invariants.md K14 (BUG-CORE-04): blocklist entries switched off in the group are reported as loss, one finding
    /// each, because the short form cannot say that an entry is off.
    func testDisabledBlocklistEntriesAreReportedAsLoss() throws {
        let rules = ["a.example", "b.example", "c.example", "d.example"].map { name in rule(name, .deny, Destination(.domain, name)) { $0.direction = nil } }
        var policy = policy(rules, block: true)
        policy.groups?[0].disabledDomains = ["a.example", "b.example", "c.example"]
        let result = try LSRulesExporter.export(policy, groupID: "g")
        XCTAssertEqual(result.report.lossFindings.count, 3, "\(result.report.findings)")
        XCTAssertEqual(Set(result.report.lossFindings.map(\.key)), ["disabledDomains"])
    }

    /// BUG-CORE-04: disabled hosts and ranges are reported too, and so is a group that is switched off for a profile.
    func testGroupStateTheFileCannotSayIsReported() throws {
        let rules = [
            rule("host", .deny, Destination(.host, "h.example")) { $0.direction = nil },
            rule("range", .deny, Destination(.ip, "203.0.113.0")) { $0.direction = nil }
        ]
        var policy = policy(rules, block: true)
        policy.groups?[0].disabledHosts = ["h.example"]
        policy.groups?[0].disabledIPRanges = ["203.0.113.0/24"]
        policy.groups?[0].disabledInProfiles = ["work", "home"]
        let result = try LSRulesExporter.export(policy, groupID: "g")
        XCTAssertEqual(Set(result.report.lossFindings.map(\.key)), ["disabledHosts", "disabledIPRanges", "disabledInProfiles"])
        XCTAssertEqual(result.report.lossFindings.count, 3)
        XCTAssertThrowsError(try LSRulesExporter.export(policy, groupID: "g", options: LSRulesExportOptions(failOnLoss: true)))
        XCTAssertTrue(try LSRulesExporter.export(self.policy(rules, block: true), groupID: "g").report.lossFindings.isEmpty, "no state, no finding")
    }
}
