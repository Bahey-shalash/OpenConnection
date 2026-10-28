import Foundation
import XCTest
@testable import PolicyCore

final class LSRulesRoundTripTests: XCTestCase {
    static let everything = """
        {
          "name": "Everything", "description": "One of every documented key.",
          "rules": [
            {"process": "/Applications/Safari.app/Contents/MacOS/Safari", "via": "/sbin/ping", "remote-hosts": ["B.example", "a.example."], \
        "direction": "outgoing", "action": "allow", "priority": "high", "ports": "443, 80, 20-30", "protocol": "tcp", "notes": "first"},
            {"process": "identifier.MLZF7K7B5R/at.obdev.littlesnitch", "remote-domains": "obdev.at", "action": "allow", "disabled": true},
            {"process": "any", "remote-addresses": "10.0.0.0/8, 192.168.0.1-192.168.0.9, 2001:db8::/32", "action": "deny", "direction": "incoming", \
        "protocol": "gre"},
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
            #"{"name": "BL", "denied-remote-domains": ["b.example", "a.example"], "denied-remote-hosts": ["h.example"], "#
            + #""denied-remote-addresses": ["10.0.0.1", "10.0.0.8-10.0.0.9"], "denied-remote-notes": "x %REMOTE%"}"#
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
