import CryptoKit
import Foundation
import Testing
@testable import PolicyCore

/// `LSRulesImporter` and its strict reader: what the documentation promises, what a bad file reports, address syntax and merging into a
/// group. The topics are in the `LSRulesImporterTests+...` files.
struct LSRulesImporterTests {
    @Test("the saved documentation pages match their recorded hashes")
    func theSavedDocumentationPagesMatchTheirRecordedHashes() throws {
        struct Sources: Decodable {
            struct Item: Decodable {
                var file: String
                var sha256: String
            }
            var sources: [Item]
        }
        let manifest = try JSONDecoder().decode(Sources.self, from: Data(contentsOf: LSRulesFixture.sourcesDirectory.appendingPathComponent("sources.json")))
        #expect(manifest.sources.count == 4)
        for item in manifest.sources {
            let bytes = try Data(contentsOf: LSRulesFixture.sourcesDirectory.appendingPathComponent(item.file))
            #expect(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() == item.sha256, "\(item.file)")
        }
    }

    @Test("both complete examples in the documentation import exactly")
    func bothCompleteExamplesInTheDocumentationImportExactly() throws {
        let examples = try LSRulesFixture.htmlExamples()
        #expect(examples.count == 2, "the page shows exactly two complete files")

        let launchBar = try LSRulesFixture.importText(examples[0], LSRulesFixture.options("launchbar"))
        #expect(launchBar.group.name == "Example Updates")
        #expect(launchBar.group.descriptionText == "Lets the example app look for updates.")
        #expect(!launchBar.report.hasLoss)
        let rule = try #require(launchBar.rules.first)
        #expect(launchBar.rules.count == 1)
        #expect(rule.action == .allow)
        #expect(rule.process?.identifyingProperty == "/Applications/LaunchBar.app/Contents/MacOS/LaunchBar")
        #expect(rule.process?.path == "/Applications/LaunchBar.app/Contents/MacOS/LaunchBar")
        #expect(rule.destination?.kind == .host)
        #expect(rule.destination?.value == "sw-update.obdev.at")
        #expect(rule.direction == .outgoing, "documented default")
        #expect(rule.ports == nil)
        #expect(rule.transport == nil)
        #expect(rule.enabled == nil)

        // The rule really matches LaunchBar's update check and nothing else.
        var engine = try PolicyEngine(policy: Policy(rules: launchBar.rules, groups: [launchBar.group]))
        let bar = ProcessIdentity(path: "/Applications/LaunchBar.app/Contents/MacOS/LaunchBar")
        #expect(engine.evaluate(LSRulesFixture.flow(names: ["sw-update.obdev.at"], process: bar)).action == .allow)
        #expect(engine.evaluate(LSRulesFixture.flow(names: ["sw-update.obdev.at"])).action == .ask)
        #expect(engine.evaluate(LSRulesFixture.flow(names: ["other.obdev.at"], process: bar)).action == .ask)

        let social = try LSRulesFixture.importText(examples[1], LSRulesFixture.options("social"))
        #expect(social.group.name == "Social Media Blocklist")
        #expect(social.rules.count == 3)
        #expect(social.rules.allSatisfy { $0.action == .deny && $0.process == nil && $0.destination?.kind == .domain && $0.direction == .outgoing })
        #expect(social.rules.compactMap(\.destination?.value).sorted() == ["facebook.com", "twitter.com", "youtube.com"])
        #expect(!social.report.hasLoss)
        #expect(!social.group.isBlocklist)

        // The same file as a blocklist group uses the recovered blocklist tree.
        let blocklist = try LSRulesFixture.importText(examples[1], LSRulesFixture.options("social", blocklist: true))
        #expect(blocklist.group.isBlocklist)
        var blockEngine = try PolicyEngine(policy: Policy(rules: blocklist.rules, groups: [blocklist.group]))
        #expect(blockEngine.evaluate(LSRulesFixture.flow(names: ["www.facebook.com"])).action == .deny)
        #expect(blockEngine.evaluate(LSRulesFixture.flow(names: ["notfacebook.com"])).action == .ask)
    }

    @Test("a process key becomes the process, helper or identifying property it names")
    func processKeyBecomesTheProcessHelperOrIdentifyingPropertyItNames() throws {
        #expect(try LSRulesFixture.importRule(#""process": "any", "remote": "any""#).process == nil)
        let safari = try LSRulesFixture.importRule(#""process": "/Applications/Safari.app/Contents/MacOS/Safari", "remote": "any""#)
        #expect(safari.process?.path == "/Applications/Safari.app/Contents/MacOS/Safari")
        let terminal = try LSRulesFixture.importRule(
            #""process": "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal", "via": "/sbin/ping", "remote": "any""#)
        #expect(terminal.helper?.path == "/sbin/ping")
        let codeID = try LSRulesFixture.importRule(#""process": "identifier.MLZF7K7B5R/at.obdev.littlesnitch", "remote": "any""#)
        #expect(codeID.process?.identifyingProperty == "identifier.MLZF7K7B5R/at.obdev.littlesnitch")
        #expect(codeID.process?.path == nil)
        #expect(ExecutableIdentifyingProperty.rank(codeID.process) == 2)
        let simulator = try LSRulesFixture.importRule(#""process": "identifier.APPLE/com.apple.Safari/simulator", "remote": "any""#)
        #expect(simulator.process?.identifyingProperty == "identifier.APPLE/com.apple.Safari/simulator")
    }

    @Test(
        "a remote keyword becomes its destination kind",
        arguments: [
            ("any", DestinationKind.any), ("local-net", .localNetwork), ("multicast", .multicast), ("broadcast", .broadcast), ("bonjour", .bonjour)
        ])
    func remoteKeywordBecomesItsDestinationKind(value: String, kind: DestinationKind) throws {
        #expect(try LSRulesFixture.importRule(#""process": "any", "remote": "\#(value)""#).destination?.kind == kind)
    }

    @Test("a host list and a domain become sorted host and domain destinations")
    func hostListAndADomainBecomeSortedHostAndDomainDestinations() throws {
        let hosts = try LSRulesFixture.importRule(#""process": "any", "remote-hosts": ["b.example", "a.example"]"#)
        #expect(hosts.destination?.kind == .host)
        #expect(hosts.destination?.values == ["a.example", "b.example"])
        #expect(hosts.destination?.value == nil)
        let domains = try LSRulesFixture.importRule(#""process": "any", "remote-domains": "example.com""#)
        #expect(domains.destination?.kind == .domain)
        #expect(domains.destination?.value == "example.com")
    }

    @Test("a direction is read as written", arguments: [("incoming", Direction.incoming), ("outgoing", .outgoing)])
    func directionIsReadAsWritten(value: String, expected: Direction) throws {
        #expect(try LSRulesFixture.importRule(#""process": "any", "remote": "any", "direction": "\#(value)""#).direction == expected)
    }

    @Test("an action is read as written", arguments: [("allow", Action.allow), ("deny", .deny), ("ask", .ask)])
    func actionIsReadAsWritten(value: String, expected: Action) throws {
        #expect(try LSRulesFixture.importRule(#""process": "any", "remote": "any", "action": "\#(value)""#).action == expected)
    }

    @Test("a priority, a disabled flag and notes are carried")
    func priorityADisabledFlagAndNotesAreCarried() throws {
        #expect(try LSRulesFixture.importRule(#""process": "any", "remote": "any", "priority": "regular""#).priority == 0)
        #expect(try LSRulesFixture.importRule(#""process": "any", "remote": "any", "priority": "high""#).priority == 1)
        #expect(try LSRulesFixture.importRule(#""process": "any", "remote": "any", "disabled": false"#).enabled == nil)
        #expect(try LSRulesFixture.importRule(#""process": "any", "remote": "any", "disabled": true"#).enabled == false)
        #expect(try LSRulesFixture.importRule(#""process": "any", "remote": "any", "notes": "why""#).notes == "why")
    }

    @Test("a rule without optional keys takes the documented defaults")
    func aRuleWithoutOptionalKeysTakesTheDocumentedDefaults() throws {
        let rule = try LSRulesFixture.importRule(#""process": "any", "remote": "any""#)
        #expect(rule.action == .ask)
        #expect(rule.direction == .outgoing)
        #expect(rule.priority == 0)
        #expect(rule.enabled == nil)
        #expect(rule.ports == nil)
        #expect(rule.transport == nil)
        #expect(rule.protocolNumber == nil)
    }

    private static func ports(_ text: String) throws -> [[UInt16]]? {
        try LSRulesFixture.importRule(#""process": "any", "remote": "any", "ports": "\#(text)""#).ports?.map { [$0.lower, $0.upper] }
    }

    @Test("any port means no port restriction")
    func anyPortMeansNoPortRestriction() throws {
        #expect(try Self.ports("any") == nil)
    }

    @Test(
        "a port list is sorted and its overlapping and adjacent ranges merge",
        arguments: [
            ("443", [[443, 443]]), ("123-456", [[123, 456]]), ("20-30, 80, 443", [[20, 30], [80, 80], [443, 443]]),
            ("443,80,20-30,25-40", [[20, 40], [80, 80], [443, 443]]), ("1-2, 3", [[1, 3]]), ("0", [[0, 0]]), (" 80 - 90 ", [[80, 90]]),
            // An explicit full range is not the same as any: flows without a port only match any.
            ("0-65535", [[0, 65535]])
        ])
    func portListIsSortedAndItsOverlappingAndAdjacentRangesMerge(text: String, expected: [[UInt16]]) throws {
        #expect(try Self.ports(text) == expected)
    }

    @Test(
        "a malformed port list is reported",
        arguments: ["", "65536", "70000", "5-1", "a", "80,", ",80", "-5", "1-2-3", "80 90", "any, 80", "+80", "8o", "٨٠"])
    func malformedPortListIsReported(bad: String) {
        #expect(!LSRulesFixture.issues(LSRulesFixture.file(rule: #""process": "any", "remote": "any", "ports": "\#(bad)""#)).isEmpty)
    }

    private static func protocolRule(_ value: String) throws -> Rule {
        try LSRulesFixture.importRule(#""process": "any", "remote": "any", "protocol": "\#(value)""#)
    }

    @Test(
        "a TCP, UDP or ICMP protocol is read by name or number",
        arguments: [("6", Transport.tcp), ("tcp", .tcp), ("TCP", .tcp), ("17", .udp), ("udp", .udp), ("1", .icmp), ("icmp", .icmp)])
    func tcpUDPOrICMPProtocolIsReadByNameOrNumber(text: String, transport: Transport) throws {
        let imported = try Self.protocolRule(text)
        #expect(imported.transport == transport)
        #expect(imported.protocolNumber == nil)
    }

    @Test("another protocol is kept as its number and matches flows by that number")
    func anotherProtocolIsKeptAsItsNumberAndMatchesFlowsByThatNumber() throws {
        let gre = try Self.protocolRule("gre")
        #expect(gre.transport == .other)
        #expect(gre.protocolNumber == 47)
        #expect(try Self.protocolRule("47").protocolNumber == 47)
        #expect(try Self.protocolRule("58").protocolNumber == 58, "ipv6-icmp is not icmp")
        #expect(try Self.protocolRule("255").protocolNumber == 255)
        // Raw protocol rules match flows by number.
        var engine = try PolicyEngine(policy: Policy(rules: [gre], groups: [RuleGroup(id: "g")]))
        #expect(engine.evaluate(LSRulesFixture.flow(port: nil, transport: .other, protocolNumber: 47)).matchingRuleIDs.count == 1)
        #expect(engine.evaluate(LSRulesFixture.flow(port: nil, transport: .other, protocolNumber: 50)).matchingRuleIDs.count == 0)
        #expect(engine.evaluate(LSRulesFixture.flow(transport: .tcp)).matchingRuleIDs.count == 0)
    }

    @Test("an unknown protocol is reported", arguments: ["0", "ip", "256", "-1", "any", "nonsense", "", "0x6", "t cp"])
    func unknownProtocolIsReported(bad: String) {
        #expect(!LSRulesFixture.issues(LSRulesFixture.file(rule: #""process": "any", "remote": "any", "protocol": "\#(bad)""#)).isEmpty)
    }

    @Test("the denied lists become deny rules and the notes template is expanded per entry")
    func theDeniedListsBecomeDenyRulesAndTheNotesTemplateIsExpandedPerEntry() throws {
        let text = """
            {"name": "B", "denied-remote-domains": ["Example.COM.", "ads.example", "example.com"],
             "denied-remote-hosts": ["tracker.example.net"],
             "denied-remote-addresses": ["203.0.113.7", "198.51.100.0-198.51.100.9", "2001:db8::/32", "203.0.113.7"],
             "denied-remote-notes": "Blocked: %REMOTE% (list B)"}
            """
        let result = try LSRulesFixture.importText(text, LSRulesFixture.options("b"))
        #expect(result.rules.count == 6)
        #expect(result.report.sourceRuleCount == 6)
        #expect(result.document.deniedDomains == ["ads.example", "example.com"])
        #expect(result.document.deniedAddresses == ["198.51.100.0-198.51.100.9", "203.0.113.7", "2001:db8::-2001:db8:ffff:ffff:ffff:ffff:ffff:ffff"])
        let byNote = Dictionary(uniqueKeysWithValues: result.rules.compactMap { rule in rule.notes.map { ($0, rule) } })
        #expect(byNote["Blocked: example.com (list B)"] != nil)
        #expect(byNote["Blocked: tracker.example.net (list B)"] != nil)
        #expect(byNote["Blocked: 203.0.113.7 (list B)"] != nil)
        #expect(byNote["Blocked: 198.51.100.0-198.51.100.9 (list B)"] != nil)
        #expect(byNote["Blocked: 2001:db8::-2001:db8:ffff:ffff:ffff:ffff:ffff:ffff (list B)"] != nil, "CIDR is stored as its canonical range")
        #expect(result.rules.allSatisfy { $0.action == .deny && $0.process == nil && $0.direction == .outgoing })
        #expect(result.report.findings.filter { $0.kind == .duplicate }.count == 2, "one repeated domain, one repeated address")
        #expect(result.report.findings.filter { $0.kind == .extensionSyntax }.count == 1)
        #expect(!result.report.hasLoss)
        // Entries without a notes template carry no notes.
        let plain = try LSRulesFixture.importText(#"{"denied-remote-hosts": ["a.example"]}"#)
        #expect(plain.rules[0].notes == nil)
        // The placeholder is replaced only in denied-remote-notes; a rule note keeps the literal text.
        let literal = try LSRulesFixture.importRule(#""process": "any", "remote": "any", "notes": "%REMOTE%""#)
        #expect(literal.notes == "%REMOTE%")
        // Unused template is reported, not dropped silently.
        let unused = try LSRulesFixture.importText(#"{"rules": [], "denied-remote-notes": "x"}"#)
        #expect(unused.report.findings.contains { $0.kind == .note && $0.key == "denied-remote-notes" })
        // Invalid entries are located precisely.
        let issues = LSRulesFixture.issues(
            #"{"denied-remote-domains": ["ok.example", "bad domain", "1.2.3.4"], "denied-remote-addresses": ["nope", "1.1.1.1-"], "#
                + #""denied-remote-hosts": "x.example"}"#
        )
        #expect(
            Set(issues.map(\.path)) == [
                "denied-remote-domains[1]", "denied-remote-domains[2]", "denied-remote-addresses[0]", "denied-remote-addresses[1]", "denied-remote-hosts"
            ])
    }

    @Test("a blocklist group takes only the denied lists")
    func aBlocklistGroupTakesOnlyTheDeniedLists() throws {
        #expect(
            LSRulesFixture.issues(
                #"{"rules": [{"process": "any", "remote": "any"}], "denied-remote-domains": ["a.example"]}"#, LSRulesFixture.options(blocklist: true)
            ).contains { $0.path == "rules" })
        let result = try LSRulesFixture.importText(
            #"{"denied-remote-domains": ["a.example"], "denied-remote-addresses": ["10.0.0.0-10.0.0.255"], "denied-remote-hosts": ["h.example"]}"#,
            LSRulesFixture.options(blocklist: true))
        #expect(result.group.isBlocklist)
        #expect(result.rules.allSatisfy { $0.direction == nil })
        var engine = try PolicyEngine(policy: Policy(rules: result.rules, groups: [result.group]))
        #expect(engine.evaluate(LSRulesFixture.flow("10.0.0.77")).action == .deny)
        #expect(engine.evaluate(LSRulesFixture.flow("10.0.1.1")).action == .ask)
        #expect(engine.evaluate(LSRulesFixture.flow(names: ["h.example"])).action == .deny)
    }
}
