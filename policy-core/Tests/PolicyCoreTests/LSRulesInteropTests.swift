import Foundation
import XCTest
@testable import PolicyCore

final class LSRulesRoundTripTests: XCTestCase {
    static let everything = """
        {
          "name": "Everything", "description": "One of every documented key.",
          "rules": [
            {"process": "/Applications/Safari.app/Contents/MacOS/Safari", "via": "/sbin/ping", "remote-hosts": ["B.example", "a.example."], "direction": "outgoing", "action": "allow", "priority": "high", "ports": "443, 80, 20-30", "protocol": "tcp", "notes": "first"},
            {"process": "identifier.MLZF7K7B5R/at.obdev.littlesnitch", "remote-domains": "obdev.at", "action": "allow", "disabled": true},
            {"process": "any", "remote-addresses": "10.0.0.0/8, 192.168.0.1-192.168.0.9, 2001:db8::/32", "action": "deny", "direction": "incoming", "protocol": "gre"},
            {"process": "any", "remote": "local-net", "action": "allow"},
            {"process": "any", "remote": "multicast"},
            {"process": "any", "remote": "broadcast", "action": "deny", "ports": "67-68", "protocol": "udp"},
            {"process": "any", "via": "identifier.APPLE/com.apple.curl", "remote": "bonjour", "action": "allow", "direction": "outgoing"},
            {"process": "any", "remote": "any", "action": "deny", "notes": "%REMOTE% stays literal here"},
            {"process": "any", "remote-domains": "ads.example", "action": "deny"},
            {"process": "any", "remote-addresses": "203.0.113.77", "action": "deny", "ports": "any", "protocol": "icmp"}
          ],
          "denied-remote-domains": ["tracker.example", "Metrics.Example."],
          "denied-remote-hosts": ["telemetry.vendor.example"],
          "denied-remote-addresses": ["198.51.100.0/24", "2001:db8:1::5"],
          "denied-remote-notes": "Blocked by Everything: %REMOTE%"
        }
        """

    private func sortedCanonical(_ rules: [Rule]) -> [String] { rules.map(LSRulesFixture.canonical).sorted() }

    func testImportExportImportIsStable() throws {
        let first = try LSRulesFixture.importText(Self.everything, LSRulesFixture.options("everything"))
        XCTAssertEqual(first.rules.count, 10 + 2 + 1 + 2)
        XCTAssertFalse(first.report.hasLoss)
        let policy = Policy(rules: first.rules, groups: [first.group])
        let exported = try LSRulesExporter.export(policy, groupID: "everything")
        XCTAssertFalse(exported.report.hasLoss, "\(exported.report.findings)")
        XCTAssertEqual(exported.report.exportedRuleCount, 15)
        XCTAssertEqual(exported.report.omittedRuleCount, 0)
        let second = try LSRulesImporter.import(exported.data, options: LSRulesFixture.options("everything"))
        XCTAssertEqual(LSRulesFixture.canonical(first.group), LSRulesFixture.canonical(second.group))
        XCTAssertEqual(first.rules.map(LSRulesFixture.canonical), second.rules.map(LSRulesFixture.canonical), "same rules, same IDs, same order")
        // The output is a fixed point: exporting the re-import gives the same bytes.
        let again = try LSRulesExporter.export(Policy(rules: second.rules, groups: [second.group]), groupID: "everything")
        XCTAssertEqual(exported.data, again.data)
    }

    func testEverythingRuleMappingIsFaithful() throws {
        let result = try LSRulesFixture.importText(Self.everything, LSRulesFixture.options("everything"))
        let first = result.rules[0]
        XCTAssertEqual(first.process?.path, "/Applications/Safari.app/Contents/MacOS/Safari")
        XCTAssertEqual(first.helper?.path, "/sbin/ping")
        XCTAssertEqual(first.destination?.kind, .host)
        XCTAssertEqual(first.destination?.values, ["a.example", "b.example"])
        XCTAssertEqual(first.action, .allow)
        XCTAssertEqual(first.priority, 1)
        XCTAssertEqual(first.transport, .tcp)
        XCTAssertEqual(first.notes, "first")
        XCTAssertEqual(first.ports?.map { [$0.lower, $0.upper] }, [[20, 30], [80, 80], [443, 443]])
        XCTAssertEqual(result.rules[1].enabled, false)
        XCTAssertEqual(result.rules[2].direction, .incoming)
        XCTAssertEqual(result.rules[2].transport, .other)
        XCTAssertEqual(result.rules[2].protocolNumber, 47)
        XCTAssertEqual(
            result.rules[2].destination?.values, ["10.0.0.0-10.255.255.255", "192.168.0.1-192.168.0.9", "2001:db8::-2001:db8:ffff:ffff:ffff:ffff:ffff:ffff"])
        XCTAssertEqual(result.rules[7].notes, "%REMOTE% stays literal here")
        XCTAssertEqual(result.rules[9].transport, .icmp)
        XCTAssertEqual(result.rules[10].notes, "Blocked by Everything: metrics.example")
        XCTAssertEqual(result.rules.last?.notes, "Blocked by Everything: 2001:db8:1::5")
        XCTAssertEqual(result.group.name, "Everything")
        XCTAssertEqual(result.group.descriptionText, "One of every documented key.")
        // PolicyCore accepts the whole group, so the engine can use it.
        XCTAssertNoThrow(try PolicyEngine(policy: Policy(rules: result.rules, groups: [result.group])))
    }

    func testBlocklistGroupRoundTripUsesTheShortForm() throws {
        let file =
            #"{"name": "BL", "denied-remote-domains": ["b.example", "a.example"], "denied-remote-hosts": ["h.example"], "denied-remote-addresses": ["10.0.0.1", "10.0.0.8-10.0.0.9"], "denied-remote-notes": "x %REMOTE%"}"#
        let first = try LSRulesFixture.importText(file, LSRulesFixture.options("bl", blocklist: true))
        let exported = try LSRulesExporter.export(Policy(rules: first.rules, groups: [first.group]), groupID: "bl")
        let text = String(decoding: exported.data, as: UTF8.self)
        XCTAssertFalse(text.contains("\"rules\""), text)
        XCTAssertTrue(text.contains("denied-remote-domains"))
        XCTAssertTrue(text.contains("x %REMOTE%"))
        let second = try LSRulesImporter.import(exported.data, options: LSRulesFixture.options("bl", blocklist: true))
        XCTAssertEqual(first.rules.map(LSRulesFixture.canonical), second.rules.map(LSRulesFixture.canonical))
        XCTAssertEqual(first.document, second.document)
        XCTAssertFalse(exported.report.hasLoss)
    }

    func testForcedShortFormFoldsOnlyWhatItCanStateExactly() throws {
        let first = try LSRulesFixture.importText(Self.everything, LSRulesFixture.options("everything"))
        let exported = try LSRulesExporter.export(
            Policy(rules: first.rules, groups: [first.group]), groupID: "everything", options: LSRulesExportOptions(shortForm: true))
        // The five rules that came from the short form fold back. The note-less ads.example rule is a minority and stays long.
        XCTAssertEqual(exported.document.deniedDomains, ["metrics.example", "tracker.example"])
        XCTAssertEqual(exported.document.deniedHosts, ["telemetry.vendor.example"])
        XCTAssertEqual(exported.document.deniedAddresses, ["198.51.100.0-198.51.100.255", "2001:db8:1::5"])
        XCTAssertEqual(exported.document.deniedNotes, "Blocked by Everything: %REMOTE%")
        XCTAssertTrue(exported.document.rules.contains { $0.remote == .domains(["ads.example"]) })
        XCTAssertTrue(exported.document.rules.contains { $0.notes == "%REMOTE% stays literal here" }, "a note that is its own text is never read as a template")
        XCTAssertEqual(exported.document.rules.count, 10)
        let second = try LSRulesImporter.import(exported.data, options: LSRulesFixture.options("everything"))
        XCTAssertEqual(
            first.rules.map(LSRulesFixture.canonical).sorted(), second.rules.map(LSRulesFixture.canonical).sorted(),
            "same rules as a set; folded entries move to the end")
    }

    func testRoundTripAcrossAddressSyntaxVariants() throws {
        for spec in [
            "10.0.0.0/8", "10.0.0.0-10.255.255.255", "2001:DB8::/32", "::ffff:1.2.3.4", "1.1.1.1, 1.1.1.2", "fe80::1-fe80::ffff, 10.0.0.1", "0.0.0.0/0, ::/0",
            "203.0.113.0/25, 203.0.113.128/25"
        ] {
            let first = try LSRulesFixture.importText(
                LSRulesFixture.file(rule: #""process": "any", "remote-addresses": "\#(spec)", "action": "deny""#), LSRulesFixture.options("a"))
            let exported = try LSRulesExporter.export(Policy(rules: first.rules, groups: [first.group]), groupID: "a")
            let second = try LSRulesImporter.import(exported.data, options: LSRulesFixture.options("a"))
            XCTAssertEqual(first.rules.map(LSRulesFixture.canonical), second.rules.map(LSRulesFixture.canonical), spec)
            XCTAssertFalse(String(decoding: exported.data, as: UTF8.self).contains("/"), "exports use the documented dash ranges, never CIDR: \(spec)")
        }
    }
}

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
}

final class LSRulesMergeTests: XCTestCase {
    private let file =
        #"{"name": "Mine", "description": "d", "rules": [{"process": "any", "remote-domains": "a.example", "action": "deny"}, {"process": "any", "remote-domains": "b.example", "action": "deny"}]}"#

    func testThreeStrategiesKeepTheDocumentedBehavior() throws {
        let imported = try LSRulesFixture.importText(file, LSRulesFixture.options("g"))
        var existingEquivalent = imported.rules[0]
        existingEquivalent.id = "legacy-id"
        existingEquivalent.enabled = false
        var stale = Rule(id: "stale", action: .allow, destination: Destination(.domain, "old.example"))
        stale.groupID = "g"
        var unrelated = Rule(id: "unrelated", action: .allow)
        unrelated.groupID = "other"
        let base = Policy(rules: [existingEquivalent, stale, unrelated], groups: [RuleGroup(id: "g"), RuleGroup(id: "other")])

        let retained = try LSRulesImporter.apply(imported, to: base, strategy: .retainExisting)
        XCTAssertEqual(retained.rules.first { $0.id == "legacy-id" }?.enabled, false, "retain keeps the existing rule and its disabled state")
        XCTAssertFalse(retained.rules.contains { $0.id == imported.rules[0].id })
        XCTAssertTrue(retained.rules.contains { $0.id == imported.rules[1].id })
        XCTAssertTrue(retained.rules.contains { $0.id == "stale" })
        XCTAssertEqual(retained.groups?.first { $0.id == "g" }?.name, "Mine", "an unnamed group takes the file's name")

        let preferred = try LSRulesImporter.apply(imported, to: base, strategy: .preferImported)
        XCTAssertFalse(preferred.rules.contains { $0.id == "legacy-id" })
        XCTAssertNil(preferred.rules.first { $0.id == imported.rules[0].id }?.enabled, "prefer-imported takes the imported (enabled) state")
        XCTAssertTrue(preferred.rules.contains { $0.id == "stale" })

        let replaced = try LSRulesImporter.apply(imported, to: base, strategy: .replaceGroup)
        XCTAssertEqual(Set(replaced.rules.map(\.id)), Set(imported.rules.map(\.id) + ["unrelated"]))
        XCTAssertEqual(replaced.groups?.count, 2)
    }

    func testReimportIsIdempotentAndAFileWithDisabledRulesKeepsThatState() throws {
        let imported = try LSRulesFixture.importText(
            file.replacingOccurrences(of: #""action": "deny"}, {"process""#, with: #""action": "deny", "disabled": true}, {"process""#),
            LSRulesFixture.options("g"))
        for strategy in [RuleImportStrategy.retainExisting, .preferImported, .replaceGroup] {
            let once = try LSRulesImporter.apply(imported, to: Policy(rules: []), strategy: strategy)
            let twice = try LSRulesImporter.apply(imported, to: once, strategy: strategy)
            XCTAssertEqual(once.rules.map(LSRulesFixture.canonical), twice.rules.map(LSRulesFixture.canonical), "\(strategy)")
            XCTAssertEqual(twice.rules.filter { $0.enabled == false }.count, 1)
        }
    }

    func testBlocklistAndOrdinaryGroupsDoNotMix() throws {
        let imported = try LSRulesFixture.importText(file, LSRulesFixture.options("g"))
        XCTAssertThrowsError(
            try LSRulesImporter.apply(imported, to: Policy(rules: [], groups: [RuleGroup(id: "g", isBlocklist: true)]), strategy: .retainExisting))
    }

    func testImportedDisabledRuleRemainsDisabledInTheEngine() throws {
        let result = try LSRulesFixture.importText(
            #"{"rules": [{"process": "any", "remote": "any", "action": "deny", "disabled": true}]}"#, LSRulesFixture.options("g"))
        var engine = try PolicyEngine(policy: Policy(rules: result.rules, groups: [result.group], mode: .silentAllow))
        XCTAssertEqual(engine.evaluate(LSRulesFixture.flow()).action, .allow, "a disabled rule never matches")
    }
}

final class LSRulesEngineIntegrationTests: XCTestCase {
    func testListAndIdentityShapesWorkInTheActiveMatcher() throws {
        let text = """
            {"rules": [
              {"process": "any", "remote-hosts": ["a.example", "b.example"], "action": "deny"},
              {"process": "any", "remote-hosts": "a.example", "action": "allow"},
              {"process": "identifier.TEAM123456/com.example.app", "remote-domains": ["x.example", "y.example"], "action": "allow"},
              {"process": "any", "remote-domains": "y.example", "action": "deny", "direction": "incoming"}
            ]}
            """
        let result = try LSRulesFixture.importText(text)
        var engine = try PolicyEngine(policy: Policy(rules: result.rules, groups: [result.group]))
        XCTAssertEqual(engine.evaluate(LSRulesFixture.flow(names: ["b.example"])).action, .deny)
        XCTAssertEqual(engine.evaluate(LSRulesFixture.flow(names: ["a.example"])).action, .allow, "a shorter list wins over a longer list")
        XCTAssertEqual(engine.evaluate(LSRulesFixture.flow(names: ["c.example"])).action, .ask)

        var app = ProcessIdentity(path: "/Applications/App.app/Contents/MacOS/App")
        app.teamIdentifier = "TEAM123456"
        app.codeIdentifier = "com.example.app"
        XCTAssertEqual(engine.evaluate(LSRulesFixture.flow(names: ["www.y.example"], process: app)).action, .allow)
        var impostor = app
        impostor.teamIdentifier = "OTHER00000"
        XCTAssertEqual(engine.evaluate(LSRulesFixture.flow(names: ["www.y.example"], process: impostor)).action, .ask)
        XCTAssertEqual(engine.evaluate(LSRulesFixture.flow(names: ["www.y.example"], process: ProcessIdentity(path: "/x"))).action, .ask)
    }

    func testSimulatorCodeIDsAreDistinct() throws {
        let result = try LSRulesFixture.importText(
            #"{"rules": [{"process": "identifier.APPLE/com.apple.Safari/simulator", "remote": "any", "action": "deny"}]}"#)
        var engine = try PolicyEngine(policy: Policy(rules: result.rules, groups: [result.group], mode: .silentAllow))
        var simulated = ProcessIdentity(path: "/sim/Safari")
        simulated.combinedIdentifier = "APPLE/com.apple.Safari/simulator"
        var real = ProcessIdentity(path: "/Applications/Safari.app/Contents/MacOS/Safari")
        real.teamIdentifier = "APPLE"
        real.codeIdentifier = "com.apple.Safari"
        XCTAssertEqual(engine.evaluate(LSRulesFixture.flow(process: simulated)).action, .deny)
        XCTAssertEqual(engine.evaluate(LSRulesFixture.flow(process: real)).action, .allow)
    }

    func testKnownExecutableClassesResolveWhatUnknownClassesCannot() throws {
        func decision(patternA: IdentityPattern, patternB: IdentityPattern) throws -> Decision {
            var a = Rule(id: "a", action: .allow)
            a.process = patternA
            var b = Rule(id: "b", action: .deny)
            b.process = patternB
            var process = ProcessIdentity(path: "/Applications/App.app/Contents/MacOS/App")
            process.teamIdentifier = "T"
            process.codeIdentifier = "C"
            var engine = try PolicyEngine(policy: Policy(rules: [a, b]))
            return engine.evaluate(LSRulesFixture.flow(process: process))
        }
        func known(_ property: String) -> IdentityPattern {
            var p = IdentityPattern()
            p.identifyingProperty = property
            return p
        }
        let path = known("/Applications/App.app/Contents/MacOS/App")
        let codeID = known("identifier.T/C")
        let resolved = try decision(patternA: path, patternB: codeID)
        XCTAssertNotEqual(resolved.selectionStatus, .unresolved, "\(resolved)")
        let flipped = try decision(patternA: codeID, patternB: path)
        XCTAssertEqual(resolved.action == .allow, flipped.action == .deny, "the outcome follows the pattern class, not the input order")
        let unknown = try decision(
            patternA: IdentityPattern(path: "/Applications/App.app/Contents/MacOS/App"), patternB: IdentityPattern(codeIdentifier: "C", teamIdentifier: "T"))
        XCTAssertEqual(unknown.selectionStatus, .unresolved, "without a class the engine still refuses to guess")
    }

    func testModelValidationOfTheNewShapes() throws {
        func rejects(_ configure: (inout Rule) -> Void, file: StaticString = #filePath, line: UInt = #line) {
            var rule = Rule(id: "r", action: .allow)
            configure(&rule)
            XCTAssertThrowsError(try PolicyEngine(policy: Policy(rules: [rule])), file: file, line: line)
        }
        rejects {
            $0.destination = {
                var d = Destination(.host, "a.example")
                d.values = ["b.example"]
                return d
            }()
        }
        rejects {
            $0.destination = {
                var d = Destination(.host)
                d.values = []
                return d
            }()
        }
        rejects {
            $0.destination = {
                var d = Destination(.host)
                d.values = ["ok.example", "bad host"]
                return d
            }()
        }
        rejects {
            $0.destination = {
                var d = Destination(.ip)
                d.values = ["10.0.0.9-10.0.0.1"]
                return d
            }()
        }
        rejects {
            $0.destination = {
                var d = Destination(.ip)
                d.values = []
                return d
            }()
        }
        rejects {
            $0.destination = {
                var d = Destination(.cidr, "10.0.0.0/8")
                d.values = ["10.0.0.0/8"]
                return d
            }()
        }
        rejects {
            $0.process = {
                var p = IdentityPattern()
                p.identifyingProperty = "relative"
                return p
            }()
        }
        rejects {
            $0.transport = .other
            $0.protocolNumber = 6
        }
        rejects {
            $0.transport = .tcp
            $0.protocolNumber = 17
        }
        rejects { $0.protocolNumber = 0 }
        rejects { $0.protocolNumber = 256 }
        XCTAssertNoThrow(
            try PolicyEngine(
                policy: Policy(rules: [
                    {
                        var r = Rule(id: "ok", action: .allow)
                        r.transport = .tcp
                        r.protocolNumber = 6
                        return r
                    }()
                ])))
    }
}
