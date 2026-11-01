import Foundation
import Testing
@testable import PolicyCore

/// Import, export and import again through the `.lsrules` file.
extension LSRulesExporterTests {
    @Test("importing, exporting and importing again is stable")
    func importingExportingAndImportingAgainIsStable() throws {
        let first = try LSRulesFixture.importText(LSRulesFixture.everything, LSRulesFixture.options("everything"))
        #expect(first.rules.count == 10 + 2 + 1 + 2)
        #expect(!first.report.hasLoss)
        let policy = Policy(rules: first.rules, groups: [first.group])
        let exported = try LSRulesExporter.export(policy, groupID: "everything")
        #expect(!exported.report.hasLoss, "\(exported.report.findings)")
        #expect(exported.report.exportedRuleCount == 15)
        #expect(exported.report.omittedRuleCount == 0)
        let second = try LSRulesImporter.import(exported.data, options: LSRulesFixture.options("everything"))
        #expect(LSRulesFixture.canonical(first.group) == LSRulesFixture.canonical(second.group))
        #expect(first.rules.map(LSRulesFixture.canonical) == second.rules.map(LSRulesFixture.canonical), "same rules, same IDs, same order")
        // The output is a fixed point: exporting the re-import gives the same bytes.
        let again = try LSRulesExporter.export(Policy(rules: second.rules, groups: [second.group]), groupID: "everything")
        #expect(exported.data == again.data)
    }

    @Test("every documented key maps faithfully")
    func everyDocumentedKeyMapsFaithfully() throws {
        let result = try LSRulesFixture.importText(LSRulesFixture.everything, LSRulesFixture.options("everything"))
        let first = result.rules[0]
        #expect(first.process?.path == "/Applications/Safari.app/Contents/MacOS/Safari")
        #expect(first.helper?.path == "/sbin/ping")
        #expect(first.destination?.kind == .host)
        #expect(first.destination?.values == ["a.example", "b.example"])
        #expect(first.action == .allow)
        #expect(first.priority == 1)
        #expect(first.transport == .tcp)
        #expect(first.notes == "first")
        #expect(first.ports?.map { [$0.lower, $0.upper] } == [[20, 30], [80, 80], [443, 443]])
        #expect(result.rules[1].enabled == false)
        #expect(result.rules[2].direction == .incoming)
        #expect(result.rules[2].transport == .other)
        #expect(result.rules[2].protocolNumber == 47)
        #expect(
            result.rules[2].destination?.values == ["10.0.0.0-10.255.255.255", "192.168.0.1-192.168.0.9", "2001:db8::-2001:db8:ffff:ffff:ffff:ffff:ffff:ffff"])
        #expect(result.rules[7].notes == "%REMOTE% stays literal here")
        #expect(result.rules[9].transport == .icmp)
        #expect(result.rules[10].notes == "Blocked by Everything: metrics.example")
        #expect(result.rules.last?.notes == "Blocked by Everything: 2001:db8:1::5")
        #expect(result.group.name == "Everything")
        #expect(result.group.descriptionText == "One of every documented key.")
        // PolicyCore accepts the whole group, so the engine can use it.
        #expect(throws: Never.self) { try PolicyEngine(policy: Policy(rules: result.rules, groups: [result.group])) }
    }

    @Test("a blocklist group round trips in the short form")
    func aBlocklistGroupRoundTripsInTheShortForm() throws {
        let file =
            #"{"name": "BL", "denied-remote-domains": ["b.example", "a.example"], "denied-remote-hosts": ["h.example"], "#
            + #""denied-remote-addresses": ["10.0.0.1", "10.0.0.8-10.0.0.9"], "denied-remote-notes": "x %REMOTE%"}"#
        let first = try LSRulesFixture.importText(file, LSRulesFixture.options("bl", blocklist: true))
        let exported = try LSRulesExporter.export(Policy(rules: first.rules, groups: [first.group]), groupID: "bl")
        let text = String(decoding: exported.data, as: UTF8.self)
        #expect(!text.contains("\"rules\""), "\(text)")
        #expect(text.contains("denied-remote-domains"))
        #expect(text.contains("x %REMOTE%"))
        let second = try LSRulesImporter.import(exported.data, options: LSRulesFixture.options("bl", blocklist: true))
        #expect(first.rules.map(LSRulesFixture.canonical) == second.rules.map(LSRulesFixture.canonical))
        #expect(first.document == second.document)
        #expect(!exported.report.hasLoss)
    }

    @Test("a forced short form folds only what it can state exactly")
    func aForcedShortFormFoldsOnlyWhatItCanStateExactly() throws {
        let first = try LSRulesFixture.importText(LSRulesFixture.everything, LSRulesFixture.options("everything"))
        let exported = try LSRulesExporter.export(
            Policy(rules: first.rules, groups: [first.group]), groupID: "everything", options: LSRulesExportOptions(shortForm: true))
        // The five rules that came from the short form fold back. The note-less ads.example rule is a minority and stays long.
        #expect(exported.document.deniedDomains == ["metrics.example", "tracker.example"])
        #expect(exported.document.deniedHosts == ["telemetry.vendor.example"])
        #expect(exported.document.deniedAddresses == ["198.51.100.0-198.51.100.255", "2001:db8:1::5"])
        #expect(exported.document.deniedNotes == "Blocked by Everything: %REMOTE%")
        #expect(exported.document.rules.contains { $0.remote == .domains(["ads.example"]) })
        #expect(exported.document.rules.contains { $0.notes == "%REMOTE% stays literal here" }, "a note that is its own text is never read as a template")
        #expect(exported.document.rules.count == 10)
        let second = try LSRulesImporter.import(exported.data, options: LSRulesFixture.options("everything"))
        #expect(
            first.rules.map(LSRulesFixture.canonical).sorted() == second.rules.map(LSRulesFixture.canonical).sorted(),
            "same rules as a set; folded entries move to the end")
    }

    @Test(
        "an address round trips in the dash syntax",
        arguments: [
            "10.0.0.0/8", "10.0.0.0-10.255.255.255", "2001:DB8::/32", "::ffff:1.2.3.4", "1.1.1.1, 1.1.1.2", "fe80::1-fe80::ffff, 10.0.0.1", "0.0.0.0/0, ::/0",
            "203.0.113.0/25, 203.0.113.128/25"
        ])
    func anAddressRoundTripsInTheDashSyntax(spec: String) throws {
        let first = try LSRulesFixture.importText(
            LSRulesFixture.file(rule: #""process": "any", "remote-addresses": "\#(spec)", "action": "deny""#), LSRulesFixture.options("a"))
        let exported = try LSRulesExporter.export(Policy(rules: first.rules, groups: [first.group]), groupID: "a")
        let second = try LSRulesImporter.import(exported.data, options: LSRulesFixture.options("a"))
        #expect(first.rules.map(LSRulesFixture.canonical) == second.rules.map(LSRulesFixture.canonical))
        #expect(!String(decoding: exported.data, as: UTF8.self).contains("/"), "exports use the documented dash ranges, never CIDR")
    }
}
