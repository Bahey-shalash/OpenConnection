import Foundation
import Testing
@testable import PolicyCore

struct LSRulesExporterTests {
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

    @Test("a rule with a model field the file has no key for is left out with a reason")
    func aRuleWithAModelFieldTheFileHasNoKeyForIsLeftOutWithAReason() throws {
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
        #expect(result.report.exportedRuleCount == 1)
        #expect(result.report.omittedRuleCount == 8)
        #expect(
            Set(result.report.findings.filter { $0.kind == .omittedRule }.compactMap(\.key)) == [
                "userID", "profileID", "lifetime", "process", "direction", "priority", "requiresLocalIdentityBaseline"
            ])
        #expect(result.report.findings.allSatisfy { !$0.message.isEmpty })
        #expect(result.document.rules.count == 1)
        #expect(throws: (any Error).self) {
            try LSRulesExporter.export(policy([rule("owner") { $0.userID = 501 }]), groupID: "g", options: LSRulesExportOptions(failOnLoss: true))
        }
    }

    /// These end at an address that is also written as an IPv4 one, so the range could not be read, and the whole file was refused with it.
    @Test("a network that cannot be written as a range is left out and said so, and the rest can be read", arguments: ["::/80", "::ffff:10.0.0.2/95"])
    func aNetworkThatIsNoRangeIsLeftOut(network: String) throws {
        let rules = [("network", network), ("fine", "2001:db8::/80")].map { id, network in
            rule(id) { $0.destination = LSRulesImporter.addressDestination([network]) }
        }
        for isBlocklist in [true, false] {
            let written = rules.map { rule in
                var rule = rule
                rule.direction = isBlocklist ? nil : .outgoing
                return rule
            }
            let result = try LSRulesExporter.export(policy(written, block: isBlocklist), groupID: "g")
            #expect(result.report.omittedRuleCount == 1 && result.report.exportedRuleCount == 1)
            #expect(result.report.findings.contains { $0.kind == .omittedRule && $0.key == "destination" })
            #expect(try LSRulesImporter.import(result.data, options: LSRulesImportOptions(groupID: "back")).rules.count == 1)
        }
        let configuration = Configuration(policy: policy(rules))
        for extensions in [true, false] {
            let backup = try LSBackup.export(configuration, options: LSBackupExportOptions(exportDate: Date(), includeCloneExtensions: extensions))
            #expect(backup.report.omittedRuleCount == (extensions ? 0 : 1))
            let back = try LSBackup.import(backup.data, options: LSBackupImportOptions(now: Date())).configuration.policy
            #expect(back.rules.count == (extensions ? 2 : 1))
            var engine = try PolicyEngine(policy: back)
            #expect(engine.evaluate(PolicyEngineTests().flow("::7")).ruleID == (extensions && network == "::/80" ? "network" : nil))
            #expect(engine.evaluate(PolicyEngineTests().flow("2001:db8::7", id: "f2")).action == .deny)
        }
    }

    @Test("presentation flags and a large priority are dropped with a report but the rule stays")
    func presentationFlagsAndALargePriorityAreDroppedWithAReportButTheRuleStays() throws {
        let result = try LSRulesExporter.export(
            policy([
                rule("flags") {
                    $0.hideFromMonitor = true
                    $0.notify = true
                    $0.playSound = true
                    $0.priority = 7
                }
            ]), groupID: "g")
        #expect(result.report.exportedRuleCount == 1)
        #expect(Set(result.report.lossFindings.compactMap(\.key)) == ["hideFromMonitor", "notify", "playSound", "priority"])
        #expect(result.report.lossFindings.allSatisfy { $0.kind == .lossy })
        #expect(result.document.rules[0].priority == .high)
    }

    @Test("splitting an any direction writes both directions, or only outgoing for names")
    func splittingAnAnyDirectionWritesBothDirectionsOrOnlyOutgoingForNames() throws {
        let rules = [rule("ip", .deny, Destination(.ip, "203.0.113.5")) { $0.direction = nil }, rule("name") { $0.direction = nil }]
        let split = try LSRulesExporter.export(policy(rules), groupID: "g", options: LSRulesExportOptions(splitAnyDirection: true))
        #expect(split.document.rules.map(\.direction) == [.incoming, .outgoing, .outgoing])
        #expect(split.report.exportedRuleCount == 3)
        #expect(!split.report.hasLoss)
        let none = try LSRulesExporter.export(policy(rules), groupID: "g")
        #expect(none.document.rules.count == 0)
        #expect(none.report.omittedRuleCount == 2)
    }

    @Test("identity patterns are written as paths or code IDs")
    func identityPatternsAreWrittenAsPathsOrCodeIDs() throws {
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
        #expect(
            result.document.rules.map(\.process) == [
                .identifier("/bin/x"), .identifier("identifier.ABCDE12345/com.example.app"), .identifier("identifier.APPLE/com.apple.Safari/simulator"), .any
            ])
        #expect(result.document.rules[3].via == "/sbin/ping")
        #expect(result.report.omittedRuleCount == 2)
    }

    @Test("destinations are written in the documented syntax")
    func destinationsAreWrittenInTheDocumentedSyntax() throws {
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
        #expect(text.contains("10.1.0.0-10.1.255.255"))
        #expect(text.contains("2001:db8::-2001:db8:0:ffff:ffff:ffff:ffff:ffff"))
        #expect(text.contains("\"api.example.com\""))
        #expect(text.contains("\"remote\": \"local-net\""))
        #expect(text.contains("\"remote\": \"any\""))
        #expect(text.contains("\"ports\": \"80-90, 443\""))
        #expect(text.contains("\"protocol\": \"udp\""))
        #expect(text.contains("\"disabled\": true"))
        #expect(result.report.findings.filter { $0.kind == .normalized }.count == 2, "both CIDR blocks are reported as rewritten")
        #expect(!result.report.hasLoss)
    }

    @Test("the exporter writes the chosen group under its ID and refuses a missing group or an invalid rule")
    func theExporterWritesTheChosenGroupUnderItsIDAndRefusesAMissingGroupOrAnInvalidRule() throws {
        let other = { () -> Rule in
            var r = Rule(id: "other", action: .allow)
            r.groupID = "h"
            return r
        }()
        let mixed = Policy(rules: [other] + policy([rule("a")]).rules, groups: [RuleGroup(id: "g"), RuleGroup(id: "h")])
        let exported = try LSRulesExporter.export(mixed, groupID: "g")
        #expect(exported.document.rules.count == 1)
        #expect(exported.document.name == "g")
        #expect(exported.report.findings.contains { $0.kind == .note && $0.key == "name" })
        #expect(throws: (any Error).self) { try LSRulesExporter.export(mixed, groupID: "missing") }
        var bad = rule("bad")
        bad.priority = Int.max
        bad.groupID = "g"
        #expect(throws: (any Error).self) { try LSRulesExporter.export(Policy(rules: [bad], groups: [RuleGroup(id: "g")]), groupID: "g") }
        // The output re-imports cleanly.
        #expect(throws: Never.self) { try LSRulesImporter.import(exported.data, options: LSRulesFixture.options("g")) }
    }

    @Test("a blocklist group with partial notes folds only consistent entries")
    func aBlocklistGroupWithPartialNotesFoldsOnlyConsistentEntries() throws {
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
        #expect(result.document.deniedNotes == "n %REMOTE%")
        #expect(result.document.deniedDomains == ["a.example", "b.example"])
        #expect(result.document.rules.count == 2, "entries whose notes do not fit the template stay as explicit rules")
        #expect(result.report.findings.contains { $0.kind == .note && $0.key == "direction" })
    }

    /// Pins invariants.md K13 and M15 (BUG-CORE-03): a notify, sound, hide or BPF rule is left out of the file with a
    /// finding; it never becomes an ordinary allow rule.
    @Test("presentation and BPF rules are never written as allow rules")
    func presentationAndBPFRulesAreNeverWrittenAsAllowRules() throws {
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
        #expect(result.document.rules.isEmpty, "no rule of these roles may reach the file: \(result.document.rules)")
        #expect(result.report.omittedRuleCount == 4)
        #expect(Set(result.report.findings.filter { $0.kind == .omittedRule }.map(\.path)) == ["rule notify", "rule sound", "rule hide", "rule bpf"])
    }

    /// Pins invariants.md K13 through the path the defect report traces: a backup's notify rule exported to `.lsrules`.
    @Test("a backup notify rule exported to LS rules gives no allow rule")
    func aBackupNotifyRuleExportedToLSRulesGivesNoAllowRule() throws {
        let backup = """
            {"bundleVersion": 8015, "groups": {"g": {"userProvidedName": "G", "isActive": true}}, "rules": [
              {"action": "notify", "owner": 1, "process": "/Applications/Notified.app/Contents/MacOS/Notified", "remote-domains": ["example.com"], "group": "g"}
            ]}
            """
        let imported = try LSBackup.import(Data(backup.utf8), options: LSBackupImportOptions(now: Date()))
        #expect(imported.configuration.policy.rules.first?.presentation == .notify)
        let exported = try LSRulesExporter.export(imported.configuration.policy, groupID: "g")
        #expect(!(exported.document.rules.contains { $0.action == .allow }), "\(exported.document.rules)")
        #expect(exported.report.findings.contains { $0.kind == .omittedRule })
    }

    /// Pins invariants.md K14 (BUG-CORE-04): blocklist entries switched off in the group are reported as loss, one finding
    /// each, because the short form cannot say that an entry is off.
    @Test("disabled blocklist entries are reported as loss")
    func disabledBlocklistEntriesAreReportedAsLoss() throws {
        let rules = ["a.example", "b.example", "c.example", "d.example"].map { name in rule(name, .deny, Destination(.domain, name)) { $0.direction = nil } }
        var policy = policy(rules, block: true)
        policy.groups?[0].disabledDomains = ["a.example", "b.example", "c.example"]
        let result = try LSRulesExporter.export(policy, groupID: "g")
        #expect(result.report.lossFindings.count == 3, "\(result.report.findings)")
        #expect(Set(result.report.lossFindings.map(\.key)) == ["disabledDomains"])
    }

    /// BUG-CORE-04: disabled hosts and ranges are reported too, and so is a group that is switched off for a profile.
    @Test("group state the file cannot say is reported")
    func groupStateTheFileCannotSayIsReported() throws {
        let rules = [
            rule("host", .deny, Destination(.host, "h.example")) { $0.direction = nil },
            rule("range", .deny, Destination(.ip, "203.0.113.0")) { $0.direction = nil }
        ]
        var policy = policy(rules, block: true)
        policy.groups?[0].disabledHosts = ["h.example"]
        policy.groups?[0].disabledIPRanges = ["203.0.113.0/24"]
        policy.groups?[0].disabledInProfiles = ["work", "home"]
        let result = try LSRulesExporter.export(policy, groupID: "g")
        #expect(Set(result.report.lossFindings.map(\.key)) == ["disabledHosts", "disabledIPRanges", "disabledInProfiles"])
        #expect(result.report.lossFindings.count == 3)
        #expect(throws: (any Error).self) { try LSRulesExporter.export(policy, groupID: "g", options: LSRulesExportOptions(failOnLoss: true)) }
        #expect(try LSRulesExporter.export(self.policy(rules, block: true), groupID: "g").report.lossFindings.isEmpty, "no state, no finding")
    }
}
