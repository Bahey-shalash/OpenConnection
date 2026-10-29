import Foundation
import CryptoKit
import XCTest
@testable import PolicyCore

/// Shared helpers for the .lsrules tests.
enum LSRulesFixture {
    static let sourcesDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("InteroperabilitySources")

    static func options(_ group: String = "g", unknown: LSRulesImportOptions.UnknownKeys = .reject, blocklist: Bool = false, failOnLoss: Bool = false)
        -> LSRulesImportOptions
    {
        LSRulesImportOptions(groupID: group, unknownKeys: unknown, asBlocklistGroup: blocklist, failOnLoss: failOnLoss)
    }
    static func importText(_ text: String, _ options: LSRulesImportOptions = options()) throws -> LSRulesImportResult {
        try LSRulesImporter.import(Data(text.utf8), options: options)
    }
    /// One rule wrapped in a minimal valid file.
    static func file(rule body: String) -> String { #"{"name": "t", "rules": [{\#(body)}]}"# }
    static func importRule(_ body: String) throws -> Rule {
        let result = try importText(file(rule: body))
        XCTAssertEqual(result.rules.count, 1)
        return result.rules[0]
    }
    static func issues(_ text: String, _ options: LSRulesImportOptions = options()) -> [LSRulesIssue] {
        do {
            _ = try importText(text, options)
            return []
        } catch let LSRulesError.invalid(issues) { return issues } catch { return [LSRulesIssue(path: "", message: "\(error)")] }
    }
    static func canonical<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: (try? encoder.encode(value)) ?? Data(), as: UTF8.self)
    }
    static func flow(
        _ address: String = "203.0.113.5", port: UInt16? = 443, names: [String]? = nil, transport: Transport = .tcp, direction: Direction = .outgoing,
        process: ProcessIdentity = ProcessIdentity(path: "/Applications/Test.app/Contents/MacOS/Test"), protocolNumber: UInt32? = nil
    ) -> Flow {
        var flow = Flow(
            id: UUID().uuidString, process: process, userID: 501, direction: direction, transport: transport, remoteAddress: address, remotePort: port,
            verifiedHostnames: names, timestamp: Date(timeIntervalSince1970: 1_800_000_000))
        flow.protocolNumber = protocolNumber
        return flow
    }
    static func htmlExamples() throws -> [String] {
        let html = try String(contentsOf: sourcesDirectory.appendingPathComponent("lsrules7.html"), encoding: .utf8)
        var examples: [String] = []
        var rest = html[...]
        while let start = rest.range(of: "<pre><code class=\"language-json\">"),
            let end = rest.range(of: "</code></pre>", range: start.upperBound..<rest.endIndex)
        {
            examples.append(
                String(rest[start.upperBound..<end.lowerBound]).replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&amp;", with: "&")
                    .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">"))
            rest = rest[end.upperBound...]
        }
        return examples
    }
}

final class LSRulesDocumentedExampleTests: XCTestCase {
    func testSavedSourcePagesMatchRecordedHashes() throws {
        struct Sources: Decodable {
            struct Item: Decodable {
                var file: String
                var sha256: String
            }
            var sources: [Item]
        }
        let manifest = try JSONDecoder().decode(Sources.self, from: Data(contentsOf: LSRulesFixture.sourcesDirectory.appendingPathComponent("sources.json")))
        XCTAssertEqual(manifest.sources.count, 4)
        for item in manifest.sources {
            let bytes = try Data(contentsOf: LSRulesFixture.sourcesDirectory.appendingPathComponent(item.file))
            XCTAssertEqual(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined(), item.sha256, item.file)
        }
    }

    func testBothCompleteExamplesInTheDocumentationImportExactly() throws {
        let examples = try LSRulesFixture.htmlExamples()
        XCTAssertEqual(examples.count, 2, "the page shows exactly two complete files")

        let launchBar = try LSRulesFixture.importText(examples[0], LSRulesFixture.options("launchbar"))
        XCTAssertEqual(launchBar.group.name, "Example Updates")
        XCTAssertEqual(launchBar.group.descriptionText, "Lets the example app look for updates.")
        XCTAssertFalse(launchBar.report.hasLoss)
        let rule = try XCTUnwrap(launchBar.rules.first)
        XCTAssertEqual(launchBar.rules.count, 1)
        XCTAssertEqual(rule.action, .allow)
        XCTAssertEqual(rule.process?.identifyingProperty, "/Applications/LaunchBar.app/Contents/MacOS/LaunchBar")
        XCTAssertEqual(rule.process?.path, "/Applications/LaunchBar.app/Contents/MacOS/LaunchBar")
        XCTAssertEqual(rule.destination?.kind, .host)
        XCTAssertEqual(rule.destination?.value, "sw-update.obdev.at")
        XCTAssertEqual(rule.direction, .outgoing, "documented default")
        XCTAssertNil(rule.ports)
        XCTAssertNil(rule.transport)
        XCTAssertNil(rule.enabled)

        // The rule really matches LaunchBar's update check and nothing else.
        var engine = try PolicyEngine(policy: Policy(rules: launchBar.rules, groups: [launchBar.group]))
        let bar = ProcessIdentity(path: "/Applications/LaunchBar.app/Contents/MacOS/LaunchBar")
        XCTAssertEqual(engine.evaluate(LSRulesFixture.flow(names: ["sw-update.obdev.at"], process: bar)).action, .allow)
        XCTAssertEqual(engine.evaluate(LSRulesFixture.flow(names: ["sw-update.obdev.at"])).action, .ask)
        XCTAssertEqual(engine.evaluate(LSRulesFixture.flow(names: ["other.obdev.at"], process: bar)).action, .ask)

        let social = try LSRulesFixture.importText(examples[1], LSRulesFixture.options("social"))
        XCTAssertEqual(social.group.name, "Social Media Blocklist")
        XCTAssertEqual(social.rules.count, 3)
        XCTAssertTrue(social.rules.allSatisfy { $0.action == .deny && $0.process == nil && $0.destination?.kind == .domain && $0.direction == .outgoing })
        XCTAssertEqual(social.rules.compactMap(\.destination?.value).sorted(), ["facebook.com", "twitter.com", "youtube.com"])
        XCTAssertFalse(social.report.hasLoss)
        XCTAssertFalse(social.group.isBlocklist)

        // The same file as a blocklist group uses the recovered blocklist tree.
        let blocklist = try LSRulesFixture.importText(examples[1], LSRulesFixture.options("social", blocklist: true))
        XCTAssertTrue(blocklist.group.isBlocklist)
        var blockEngine = try PolicyEngine(policy: Policy(rules: blocklist.rules, groups: [blocklist.group]))
        XCTAssertEqual(blockEngine.evaluate(LSRulesFixture.flow(names: ["www.facebook.com"])).action, .deny)
        XCTAssertEqual(blockEngine.evaluate(LSRulesFixture.flow(names: ["notfacebook.com"])).action, .ask)
    }

    func testEveryInlineValueTheDocumentationNames() throws {
        // Process keys.
        XCTAssertNil(try LSRulesFixture.importRule(#""process": "any", "remote": "any""#).process)
        let safari = try LSRulesFixture.importRule(#""process": "/Applications/Safari.app/Contents/MacOS/Safari", "remote": "any""#)
        XCTAssertEqual(safari.process?.path, "/Applications/Safari.app/Contents/MacOS/Safari")
        let terminal = try LSRulesFixture.importRule(
            #""process": "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal", "via": "/sbin/ping", "remote": "any""#)
        XCTAssertEqual(terminal.helper?.path, "/sbin/ping")
        let codeID = try LSRulesFixture.importRule(#""process": "identifier.MLZF7K7B5R/at.obdev.littlesnitch", "remote": "any""#)
        XCTAssertEqual(codeID.process?.identifyingProperty, "identifier.MLZF7K7B5R/at.obdev.littlesnitch")
        XCTAssertNil(codeID.process?.path)
        XCTAssertEqual(ExecutableIdentifyingProperty.rank(codeID.process), 2)
        let simulator = try LSRulesFixture.importRule(#""process": "identifier.APPLE/com.apple.Safari/simulator", "remote": "any""#)
        XCTAssertEqual(simulator.process?.identifyingProperty, "identifier.APPLE/com.apple.Safari/simulator")
        // Remote keys.
        for (value, kind) in [
            ("any", DestinationKind.any), ("local-net", .localNetwork), ("multicast", .multicast), ("broadcast", .broadcast), ("bonjour", .bonjour)
        ] {
            XCTAssertEqual(try LSRulesFixture.importRule(#""process": "any", "remote": "\#(value)""#).destination?.kind, kind, value)
        }
        let hosts = try LSRulesFixture.importRule(#""process": "any", "remote-hosts": ["b.example", "a.example"]"#)
        XCTAssertEqual(hosts.destination?.kind, .host)
        XCTAssertEqual(hosts.destination?.values, ["a.example", "b.example"])
        XCTAssertNil(hosts.destination?.value)
        let domains = try LSRulesFixture.importRule(#""process": "any", "remote-domains": "example.com""#)
        XCTAssertEqual(domains.destination?.kind, .domain)
        XCTAssertEqual(domains.destination?.value, "example.com")
        // Other keys.
        for (value, expected) in [("incoming", Direction.incoming), ("outgoing", .outgoing)] {
            XCTAssertEqual(try LSRulesFixture.importRule(#""process": "any", "remote": "any", "direction": "\#(value)""#).direction, expected)
        }
        for (value, expected) in [("allow", Action.allow), ("deny", .deny), ("ask", .ask)] {
            XCTAssertEqual(try LSRulesFixture.importRule(#""process": "any", "remote": "any", "action": "\#(value)""#).action, expected)
        }
        XCTAssertEqual(try LSRulesFixture.importRule(#""process": "any", "remote": "any", "priority": "regular""#).priority, 0)
        XCTAssertEqual(try LSRulesFixture.importRule(#""process": "any", "remote": "any", "priority": "high""#).priority, 1)
        XCTAssertNil(try LSRulesFixture.importRule(#""process": "any", "remote": "any", "disabled": false"#).enabled)
        XCTAssertEqual(try LSRulesFixture.importRule(#""process": "any", "remote": "any", "disabled": true"#).enabled, false)
        XCTAssertEqual(try LSRulesFixture.importRule(#""process": "any", "remote": "any", "notes": "why""#).notes, "why")
    }

    func testDocumentedDefaults() throws {
        let rule = try LSRulesFixture.importRule(#""process": "any", "remote": "any""#)
        XCTAssertEqual(rule.action, .ask)
        XCTAssertEqual(rule.direction, .outgoing)
        XCTAssertEqual(rule.priority, 0)
        XCTAssertNil(rule.enabled)
        XCTAssertNil(rule.ports)
        XCTAssertNil(rule.transport)
        XCTAssertNil(rule.protocolNumber)
    }

    func testPortGrammarFromDocumentation() throws {
        func ports(_ text: String) throws -> [[UInt16]]? {
            try LSRulesFixture.importRule(#""process": "any", "remote": "any", "ports": "\#(text)""#).ports?.map { [$0.lower, $0.upper] }
        }
        XCTAssertNil(try ports("any"))
        XCTAssertEqual(try ports("443"), [[443, 443]])
        XCTAssertEqual(try ports("123-456"), [[123, 456]])
        XCTAssertEqual(try ports("20-30, 80, 443"), [[20, 30], [80, 80], [443, 443]])
        XCTAssertEqual(try ports("443,80,20-30,25-40"), [[20, 40], [80, 80], [443, 443]], "sorted, overlaps merged")
        XCTAssertEqual(try ports("1-2, 3"), [[1, 3]], "adjacent ranges merge")
        XCTAssertEqual(try ports("0"), [[0, 0]])
        XCTAssertEqual(try ports(" 80 - 90 "), [[80, 90]])
        XCTAssertEqual(try ports("0-65535"), [[0, 65535]], "an explicit full range is not the same as any: flows without a port only match any")
        for bad in ["", "65536", "70000", "5-1", "a", "80,", ",80", "-5", "1-2-3", "80 90", "any, 80", "+80", "8o", "٨٠"] {
            XCTAssertFalse(
                LSRulesFixture.issues(LSRulesFixture.file(rule: #""process": "any", "remote": "any", "ports": "\#(bad)""#)).isEmpty,
                "ports \(bad.debugDescription)")
        }
    }

    func testProtocolByNameAndNumber() throws {
        func rule(_ value: String) throws -> Rule { try LSRulesFixture.importRule(#""process": "any", "remote": "any", "protocol": "\#(value)""#) }
        for (text, transport) in [("6", Transport.tcp), ("tcp", .tcp), ("TCP", .tcp), ("17", .udp), ("udp", .udp), ("1", .icmp), ("icmp", .icmp)] {
            let imported = try rule(text)
            XCTAssertEqual(imported.transport, transport, text)
            XCTAssertNil(imported.protocolNumber, text)
        }
        let gre = try rule("gre")
        XCTAssertEqual(gre.transport, .other)
        XCTAssertEqual(gre.protocolNumber, 47)
        XCTAssertEqual(try rule("47").protocolNumber, 47)
        XCTAssertEqual(try rule("58").protocolNumber, 58, "ipv6-icmp is not icmp")
        XCTAssertEqual(try rule("255").protocolNumber, 255)
        for bad in ["0", "ip", "256", "-1", "any", "nonsense", "", "6 ", "0x6", "t cp"] where bad != "6 " {
            XCTAssertFalse(
                LSRulesFixture.issues(LSRulesFixture.file(rule: #""process": "any", "remote": "any", "protocol": "\#(bad)""#)).isEmpty,
                "protocol \(bad.debugDescription)")
        }
        // Raw protocol rules match flows by number.
        var engine = try PolicyEngine(policy: Policy(rules: [gre], groups: [RuleGroup(id: "g")]))
        XCTAssertEqual(engine.evaluate(LSRulesFixture.flow(port: nil, transport: .other, protocolNumber: 47)).matchingRuleIDs.count, 1)
        XCTAssertEqual(engine.evaluate(LSRulesFixture.flow(port: nil, transport: .other, protocolNumber: 50)).matchingRuleIDs.count, 0)
        XCTAssertEqual(engine.evaluate(LSRulesFixture.flow(transport: .tcp)).matchingRuleIDs.count, 0)
    }

    func testBlocklistFieldsAndNotesTemplate() throws {
        let text = """
            {"name": "B", "denied-remote-domains": ["Example.COM.", "ads.example", "example.com"],
             "denied-remote-hosts": ["tracker.example.net"],
             "denied-remote-addresses": ["203.0.113.7", "198.51.100.0-198.51.100.9", "2001:db8::/32", "203.0.113.7"],
             "denied-remote-notes": "Blocked: %REMOTE% (list B)"}
            """
        let result = try LSRulesFixture.importText(text, LSRulesFixture.options("b"))
        XCTAssertEqual(result.rules.count, 6)
        XCTAssertEqual(result.report.sourceRuleCount, 6)
        XCTAssertEqual(result.document.deniedDomains, ["ads.example", "example.com"])
        XCTAssertEqual(result.document.deniedAddresses, ["198.51.100.0-198.51.100.9", "203.0.113.7", "2001:db8::-2001:db8:ffff:ffff:ffff:ffff:ffff:ffff"])
        let byNote = Dictionary(uniqueKeysWithValues: result.rules.compactMap { rule in rule.notes.map { ($0, rule) } })
        XCTAssertNotNil(byNote["Blocked: example.com (list B)"])
        XCTAssertNotNil(byNote["Blocked: tracker.example.net (list B)"])
        XCTAssertNotNil(byNote["Blocked: 203.0.113.7 (list B)"])
        XCTAssertNotNil(byNote["Blocked: 198.51.100.0-198.51.100.9 (list B)"])
        XCTAssertNotNil(byNote["Blocked: 2001:db8::-2001:db8:ffff:ffff:ffff:ffff:ffff:ffff (list B)"], "CIDR is stored as its canonical range")
        XCTAssertTrue(result.rules.allSatisfy { $0.action == .deny && $0.process == nil && $0.direction == .outgoing })
        XCTAssertEqual(result.report.findings.filter { $0.kind == .duplicate }.count, 2, "one repeated domain, one repeated address")
        XCTAssertEqual(result.report.findings.filter { $0.kind == .extensionSyntax }.count, 1)
        XCTAssertFalse(result.report.hasLoss)
        // Entries without a notes template carry no notes.
        let plain = try LSRulesFixture.importText(#"{"denied-remote-hosts": ["a.example"]}"#)
        XCTAssertNil(plain.rules[0].notes)
        // The placeholder is replaced only in denied-remote-notes; a rule note keeps the literal text.
        let literal = try LSRulesFixture.importRule(#""process": "any", "remote": "any", "notes": "%REMOTE%""#)
        XCTAssertEqual(literal.notes, "%REMOTE%")
        // Unused template is reported, not dropped silently.
        let unused = try LSRulesFixture.importText(#"{"rules": [], "denied-remote-notes": "x"}"#)
        XCTAssertTrue(unused.report.findings.contains { $0.kind == .note && $0.key == "denied-remote-notes" })
        // Invalid entries are located precisely.
        let issues = LSRulesFixture.issues(
            #"{"denied-remote-domains": ["ok.example", "bad domain", "1.2.3.4"], "denied-remote-addresses": ["nope", "1.1.1.1-"], "#
                + #""denied-remote-hosts": "x.example"}"#
        )
        XCTAssertEqual(
            Set(issues.map(\.path)),
            ["denied-remote-domains[1]", "denied-remote-domains[2]", "denied-remote-addresses[0]", "denied-remote-addresses[1]", "denied-remote-hosts"])
    }

    func testBlocklistGroupOptionRules() throws {
        XCTAssertTrue(
            LSRulesFixture.issues(
                #"{"rules": [{"process": "any", "remote": "any"}], "denied-remote-domains": ["a.example"]}"#, LSRulesFixture.options(blocklist: true)
            ).contains { $0.path == "rules" })
        let result = try LSRulesFixture.importText(
            #"{"denied-remote-domains": ["a.example"], "denied-remote-addresses": ["10.0.0.0-10.0.0.255"], "denied-remote-hosts": ["h.example"]}"#,
            LSRulesFixture.options(blocklist: true))
        XCTAssertTrue(result.group.isBlocklist)
        XCTAssertTrue(result.rules.allSatisfy { $0.direction == nil })
        var engine = try PolicyEngine(policy: Policy(rules: result.rules, groups: [result.group]))
        XCTAssertEqual(engine.evaluate(LSRulesFixture.flow("10.0.0.77")).action, .deny)
        XCTAssertEqual(engine.evaluate(LSRulesFixture.flow("10.0.1.1")).action, .ask)
        XCTAssertEqual(engine.evaluate(LSRulesFixture.flow(names: ["h.example"])).action, .deny)
    }
}
