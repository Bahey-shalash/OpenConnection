import Foundation
import Testing
@testable import PolicyCore

/// `.lsbackup` export: the writer format of build 8015, key order, omissions and what a default export cannot say.
struct LSBackupExporterTests {
    private func data(_ text: String) -> Data { LSBackupFixture.data(text) }
    private func object(_ data: Data) throws -> [String: Any] { try LSBackupFixture.object(data) }
    private func sampleConfiguration() -> Configuration { LSBackupFixture.sampleConfiguration() }
    private let now = LSBackupFixture.now

    @Test("the writer follows the format of the specification")
    func theWriterFollowsTheFormatOfTheSpecification() throws {
        let exported = try LSBackup.export(sampleConfiguration(), options: LSBackupExportOptions(exportDate: Date(timeIntervalSince1970: 1_790_000_000)))
        let text = String(decoding: exported.data, as: UTF8.self)
        #expect(text.hasPrefix("{\n  \""), "pretty printed")
        #expect(!text.contains("\\/"), "slashes are not escaped")
        #expect(text.contains("\"/Applications/Example.app/Contents/MacOS/Example\""))
        #expect(text.contains("\"Web / API\""))
        #expect(text.contains("\"expiryDate\" : \"2030-03-17T17:46:40Z\""), "ISO 8601 date, whole seconds, UTC")
        #expect(LSBackup.sniff(exported.data) == .json)

        let top = try object(exported.data)
        let expectedTop = Set(LSBackupKeys.topLevel).subtracting([
            "defaultProfile", "statisticsModelCreationDate", "blocklistStatistics", "massDeploymentLicenseKey", "massDeploymentLicenseOwner"
        ])
        #expect(Set(top.keys) == expectedTop, "19 keys: the optional ones and the decode-only ones are absent")
        #expect(top["bundleVersion"] as? Int == 8015)
        let rules = try #require(top["rules"] as? [[String: Any]])
        #expect(rules.count == 9, "7 rules plus the hide and sound entries of the legacy flags")
        for rule in rules {
            #expect(Set(rule.keys).isSubset(of: Set(LSBackupKeys.rule)), "only spec keys: \(rule.keys)")
            #expect(rule["creationDate"] != nil)
            #expect(rule["modificationDate"] != nil)
            #expect(rule["origin"] != nil)
            #expect(rule["action"] != nil)
        }
        let byAction = Dictionary(grouping: rules, by: { $0["action"] as? String ?? "?" })
        #expect(Set(byAction.keys) == ["allow", "deny", "ask", "notify", "hide-from-monitor", "play-sound"])
        let web = try #require(rules.first { ($0["remote-domains"] as? [String]) == ["example.com"] && $0["process"] != nil })
        #expect(web["ports"] as? String == "443,8000-8100")
        #expect(web["protocol"] as? String == "tcp")
        #expect(web["lifetime"] as? Int == 2)
        #expect(web["direction"] as? String == "both", "no direction means both")
        #expect(web["priority"] == nil)
        #expect(try #require(rules.first { ($0["remote-hosts"] as? [String]) == ["a.example", "b.example"] })["direction"] == nil, "outgoing is omitted")
        #expect(web["disabled"] == nil)
        #expect(web["approved"] == nil)
        #expect(web["owner"] as? Int == 1)
        #expect(web["group"] as? String == "mine")
        #expect(web["uid"] == nil)
        let user = try #require(rules.first { $0["uid"] as? Int == 501 })
        #expect(user["direction"] as? String == "incoming")
        #expect(user["priority"] as? String == "high")
        #expect(user["disabled"] as? Bool == true)
        #expect(user["remote-addresses"] as? [String] == ["10.0.0.0-10.255.255.255"])
        #expect(user["via"] as? String == "identifier.ABCDE12345/org.example.helper")
        #expect(user["owner"] == nil)
        #expect(user["profile"] as? String == "home")
        let proto = try #require(rules.first { $0["remote"] as? String == "local-net" })
        #expect(proto["protocol"] as? String == "47", "decimal string for other protocols")
        #expect(proto["approved"] as? Bool == false)
        #expect(proto["direction"] as? String == "both")
        let notify = try #require(byAction["notify"]?.first)
        #expect(notify["notificationActionCondition"] as? Int == 1)
        let groups = try #require(top["groups"] as? [String: [String: Any]])
        #expect(groups["mine"]?["userProvidedName"] as? String == "Mine")
        #expect(groups["ads"]?["isBlocklist"] as? Bool == true)
        #expect(top["disabledDomainsInLists"] as? [String] == ["off.example"])
        #expect((top["users"] as? [[String: Any]])?.compactMap { $0["uid"] as? Int } == [501])
        #expect(top["x-openconnection"] == nil, "clone extensions are off by default")
        #expect((top["networkTriggers"] as? [[String: Any]])?.count == 2)
    }

    @Test("keys are sorted and the bytes are stable")
    func keysAreSortedAndTheBytesAreStable() throws {
        let exported = try LSBackup.export(sampleConfiguration(), options: LSBackupExportOptions(exportDate: Date(timeIntervalSince1970: 1_790_000_000)))
        let text = String(decoding: exported.data, as: UTF8.self)
        let tops = [
            "bundleVersion", "disabledDomainsInLists", "factoryRuleSetVersion", "globalDefaults", "groups", "knownNEs", "networkTriggers",
            "noProfilePseudoProfile", "profiles", "rules", "users"
        ]
        var last = text.startIndex
        for key in tops {
            let range = try #require(text.range(of: "\n  \"\(key)\" : ", range: last..<text.endIndex), "key \(key) in sorted order")
            last = range.upperBound
        }
        let decoded = try LSBackup.decode(exported.data).document
        #expect(try LSBackup.encode(decoded) == exported.data, "decode then encode reproduces the bytes")
        #expect(
            try LSBackup.export(sampleConfiguration(), options: LSBackupExportOptions(exportDate: Date(timeIntervalSince1970: 1_790_000_000))).data
                == exported.data, "deterministic")
    }

    // MARK: Round trips

    @Test("a router's hardware address goes along with our extension keys, and is reported as dropped without them")
    func aRoutersHardwareAddressGoesAlong() throws {
        let network = NetworkMatch(networkFingerprint: "gw:192.168.1.1", routerHardwareAddress: "10:00:00:00:00:01")
        let configuration = Configuration(policy: Policy(rules: []), profiles: [Profile(id: "home", name: "Home", networks: [network])])
        let date = Date(timeIntervalSince1970: 1_790_000_000)
        let whole = try LSBackup.export(configuration, options: LSBackupExportOptions(exportDate: date, includeCloneExtensions: true))
        #expect(try LSBackup.import(whole.data, options: LSBackupImportOptions(now: date)).configuration.profiles.first?.networks == [network])
        #expect(!whole.report.findings.contains { $0.key == "routerHardwareAddress" })
        let plain = try LSBackup.export(configuration, options: LSBackupExportOptions(exportDate: date))
        #expect(!String(decoding: plain.data, as: UTF8.self).contains("10:00:00:00:00:01"))
        #expect(plain.report.findings.contains { $0.key == "routerHardwareAddress" })
    }

    @Test("the export omits rules that cannot be stated and says why")
    func theExportOmitsRulesThatCannotBeStatedAndSaysWhy() throws {
        func rule(_ id: String, _ edit: (inout Rule) -> Void) -> Rule {
            var r = Rule(id: id, action: .allow, destination: Destination(.domain, "example.com"))
            edit(&r)
            return r
        }
        let rules = [
            rule("once") { $0.lifetime = Lifetime(.once) },
            rule("bpf") { $0.bpfTarget = true },
            rule("baseline") { $0.requiresLocalIdentityBaseline = true },
            rule("trusted-path") { $0.process = IdentityPattern(path: "/Applications/A.app/Contents/MacOS/A", requireTrustedSignature: true) },
            rule("trusted-deny") {
                $0.action = .deny
                $0.process = IdentityPattern(requireTrustedSignature: true)
            },
            rule("priority") { $0.priority = 7 },
            rule("trusted-any") { $0.process = IdentityPattern(requireTrustedSignature: true) },
            rule("token") { $0.lifetime = Lifetime(.untilLogout, token: "session") },
            rule("full-ports") { $0.ports = [PortRange(0, 65535)] }
        ]
        let exported = try LSBackup.export(Configuration(policy: Policy(rules: rules)), options: LSBackupExportOptions(exportDate: Date()))
        #expect(exported.report.sourceRuleCount == 9)
        #expect(exported.report.omittedRuleCount == 6)
        #expect(exported.report.carriedRuleCount == 3)
        #expect(
            Set(exported.report.findings(of: .omittedRule).map(\.path)) == [
                "rule once", "rule bpf", "rule baseline", "rule trusted-path", "rule trusted-deny", "rule priority"
            ])
        #expect(exported.report.findings.contains { $0.kind == .lossy && $0.key == "lifetime" }, "a token lifetime is written without its token")
        #expect(exported.report.findings.contains { $0.kind == .normalized && $0.key == "ports" })
        let written = try #require(try object(exported.data)["rules"] as? [[String: Any]])
        #expect(written.count == 3)
        #expect(written.first { $0["requiresTrustedSignatureForAnyProcess"] != nil }?["requiresTrustedSignatureForAnyProcess"] as? Bool == true)
        #expect(written.first { $0["lifetime"] != nil }?["lifetime"] as? Int == 4)
        #expect(written.first { $0["ports"] != nil } == nil)
        #expect(throws: (any Error).self) {
            try LSBackup.export(Configuration(policy: Policy(rules: rules)), options: LSBackupExportOptions(exportDate: Date(), failOnLoss: true))
        }
        // Baseline survives with clone extensions on.
        let withExtensions = try LSBackup.export(
            Configuration(policy: Policy(rules: [rule("baseline") { $0.requiresLocalIdentityBaseline = true }])),
            options: LSBackupExportOptions(exportDate: Date(), includeCloneExtensions: true))
        #expect(withExtensions.report.omittedRuleCount == 0)
        let back = try LSBackup.import(withExtensions.data, options: LSBackupImportOptions(now: Date()))
        #expect(back.configuration.policy.rules.first?.requiresLocalIdentityBaseline == true)
        #expect(back.configuration.policy.rules.first?.id == "baseline")
    }

    /// The format has one list of switched-off entries for all blocklists, so a name allowed in one list was allowed in every other one too.
    @Test("our own backup keeps what is switched off in one blocklist out of the others")
    func ourOwnBackupKeepsWhatIsSwitchedOffForEachBlocklist() throws {
        let groups = [
            RuleGroup(id: "a", isBlocklist: true, disabledDomains: ["shared.example"], disabledIPRanges: ["192.0.2.0/24"]),
            RuleGroup(id: "b", isBlocklist: true), RuleGroup(id: "c", isBlocklist: true, disabledHosts: ["h.example"])
        ]
        let rules = ["a", "b"].map { group in
            var rule = Rule(id: "in-\(group)", action: .deny, destination: Destination(.domain, "shared.example"))
            rule.groupID = group
            return rule
        }
        let configuration = Configuration(policy: Policy(rules: RuleList(rules), groups: groups))
        for extensions in [true, false] {
            let exported = try LSBackup.export(configuration, options: LSBackupExportOptions(exportDate: now, includeCloneExtensions: extensions))
            #expect(exported.report.findings.contains { $0.key == "disabledDomainsInLists" } == !extensions)
            let back = try LSBackup.import(exported.data, options: LSBackupImportOptions(now: now)).configuration
            var engine = try PolicyEngine(policy: back.policy)
            #expect(engine.evaluate(PolicyEngineTests().flow("203.0.113.5", host: "shared.example")).ruleID == (extensions ? "in-b" : nil))
            if extensions { #expect(back.policy.groups?.map { $0.disabledDomains ?? [] } == [["shared.example"], [], []]) }
            if extensions { #expect(back.policy.groups?.map { $0.disabledHosts ?? [] } == [[], [], ["h.example"]]) }
            if extensions { #expect(back.policy.groups?.map { $0.disabledIPRanges ?? [] } == [["192.0.2.0/24"], [], []]) }
        }
        let exported = try LSBackup.export(configuration, options: LSBackupExportOptions(exportDate: now, includeCloneExtensions: true))
        var broken = try object(exported.data)
        var ours = try #require(broken[LSBackupKeys.cloneTopLevel] as? [String: Any])
        ours["disabledEntries"] = ["a": ["domains": 5]]
        broken[LSBackupKeys.cloneTopLevel] = ours
        let strict = try LSBackup.import(JSONSerialization.data(withJSONObject: broken), options: LSBackupImportOptions(now: now))
        #expect(strict.configuration.policy.groups?.allSatisfy { $0.disabledDomains == nil } == true)
        #expect(strict.report.findings.contains { $0.key == "disabledEntries" })
    }

    /// The app and the command line name a signed program like this, so nearly every rule for a program was missing after a restore.
    @Test("a rule for a signed program comes back from our own backup exactly, and for other readers it fits no program")
    func aRuleForASignedProgramComesBackExactly() throws {
        let patterns = [
            IdentityPattern(codeIdentifier: "com.example.app", teamIdentifier: "ABCDE12345", requireTrustedSignature: true),
            IdentityPattern(path: "/usr/bin/curl", codeIdentifier: "com.apple.curl"), IdentityPattern(codeIdentifier: "com.example.tool"),
            IdentityPattern(path: "/Applications/A.app/Contents/MacOS/A", codeIdentifier: "a", teamIdentifier: "T", requireTrustedSignature: true)
        ]
        let rules = patterns.enumerated().flatMap { number, pattern in
            [Action.allow, .deny].map { action in
                var rule = Rule(id: "\(action)-\(number)", action: action, destination: Destination(.domain, "example.com"))
                rule.process = pattern
                rule.helper = number == 0 ? pattern : nil
                return rule
            }
        }
        var anyTrusted = Rule(id: "trusted-deny", action: .deny, destination: Destination(.any))
        anyTrusted.process = IdentityPattern(requireTrustedSignature: true)
        let configuration = Configuration(policy: Policy(rules: RuleList(rules + [anyTrusted])))
        let exported = try LSBackup.export(configuration, options: LSBackupExportOptions(exportDate: now, includeCloneExtensions: true))
        #expect(exported.report.omittedRuleCount == 0)
        let back = try LSBackup.import(exported.data, options: LSBackupImportOptions(now: now))
        #expect(Array(back.configuration.policy.rules) == Array(configuration.policy.rules))

        var elsewhere = exported.document
        for index in elsewhere.rules.indices { (elsewhere.rules[index].cloneProcess, elsewhere.rules[index].cloneHelper) = (nil, nil) }
        var engine = try PolicyEngine(policy: LSBackup.map(elsewhere, options: LSBackupImportOptions(now: now)).configuration.policy)
        var flow = PolicyEngineTests().flow("203.0.113.5", host: "example.com")
        for (number, pattern) in patterns.enumerated() {
            flow.id = "\(number)"
            flow.process = ProcessIdentity(
                path: pattern.path ?? "/x", codeIdentifier: pattern.codeIdentifier, teamIdentifier: pattern.teamIdentifier, signatureTrusted: true)
            #expect(engine.evaluate(flow).ruleID == nil)
        }
        var broken = try object(exported.data)
        let written = try #require(broken["rules"] as? [[String: Any]])
        broken["rules"] = written.map { $0.merging([LSBackupKeys.cloneRuleProcess: ["path": 5]]) { $1 } }
        let refused = try LSBackup.import(JSONSerialization.data(withJSONObject: broken), options: LSBackupImportOptions(now: now))
        #expect(refused.configuration.policy.rules.isEmpty, "a program that cannot be read is not taken for another")
    }

    /// The flags become entries of their own, and only an allow entry can say that the signature has to be trusted.
    @Test("hiding what trusted programs do is not written as hiding everything")
    func hidingTrustedProgramsIsNotWrittenAsHidingEverything() throws {
        var trusted = Rule(id: "trusted", action: .allow)
        trusted.process = IdentityPattern(requireTrustedSignature: true)
        trusted.hideFromMonitor = true
        trusted.notify = true
        var program = Rule(id: "program", action: .allow)
        program.process = IdentityPattern(path: "/usr/bin/curl")
        program.hideFromMonitor = true
        let exported = try LSBackup.export(Configuration(policy: Policy(rules: [trusted, program])), options: LSBackupExportOptions(exportDate: now))
        let back = try LSBackup.import(exported.data, options: LSBackupImportOptions(now: now)).configuration.policy.rules
        #expect(back.filter { $0.presentation != nil }.map { $0.process?.path } == ["/usr/bin/curl"])
        #expect(back.filter { $0.presentation == nil }.count == 2)
        #expect(Set(exported.report.lossFindings.compactMap(\.key)) == ["hide-from-monitor", "notify"])
        let whole = try LSBackup.export(
            Configuration(policy: Policy(rules: [trusted, program])), options: LSBackupExportOptions(exportDate: now, includeCloneExtensions: true))
        let restored = try LSBackup.import(whole.data, options: LSBackupImportOptions(now: now)).configuration.policy.rules
        #expect(restored.filter { $0.presentation != nil }.map { $0.process?.requireTrustedSignature } == [true, true, nil], "our own keys can say it")
    }

    @Test("identifying properties are written as they are")
    func identifyingPropertiesAreWrittenAsTheyAre() throws {
        var path = Rule(id: "p", action: .allow)
        path.process = IdentityPattern()
        path.process?.identifyingProperty = "path.Applications/Example.app/Contents/MacOS/Example"
        var group = Rule(id: "g", action: .deny)
        group.process = IdentityPattern()
        group.process?.identifyingProperty = "appGroup.macOS"
        let exported = try LSBackup.export(Configuration(policy: Policy(rules: [path, group])), options: LSBackupExportOptions(exportDate: Date()))
        let rules = try #require(try object(exported.data)["rules"] as? [[String: Any]])
        #expect(Set(rules.compactMap { $0["process"] as? String }) == ["path.Applications/Example.app/Contents/MacOS/Example", "appGroup.macOS"])
        let back = try LSBackup.import(exported.data, options: LSBackupImportOptions(now: Date()))
        #expect(
            Set(back.configuration.policy.rules.compactMap { $0.process?.identifyingProperty }) == [
                "path.Applications/Example.app/Contents/MacOS/Example", "appGroup.macOS"
            ])
    }

    // MARK: Unknown keys and versions

    /// BUG-CORE-04: a default export has no key for it, so the group's profiles are reported as loss; a profile the backup does not
    /// have, or a group it does not have, is dropped from the extension with a finding.
    @Test("a group switched off for a profile is reported without the extension")
    func aGroupSwitchedOffForAProfileIsReportedWithoutTheExtension() throws {
        var entry = Rule(id: "telemetry", action: .deny, destination: Destination(.domain, "telemetry.example"))
        entry.groupID = "list"
        var list = RuleGroup(id: "list", isBlocklist: true, name: "Telemetry")
        list.disabledInProfiles = ["work"]
        let configuration = Configuration(policy: Policy(rules: [entry], groups: [list]), profiles: [Profile(id: "work", name: "Work")])
        let plain = try LSBackup.export(configuration, options: LSBackupExportOptions(exportDate: now))
        #expect(plain.report.findings(of: .lossy).contains { $0.key == "disabledInProfiles" }, "\(plain.report.findings)")
        #expect(!String(decoding: plain.data, as: UTF8.self).contains("groupsDisabledInProfiles"))
        let hand = """
            {"bundleVersion": 8015, "groups": {"g": {"userProvidedName": "G", "isActive": true}}, "profiles": {"p": {"name": "P"}},
             "x-openconnection": {"format": 1, "groupsDisabledInProfiles": {"g": ["p", "gone"], "nope": ["p"]}}}
            """
        let imported = try LSBackup.import(data(hand), options: LSBackupImportOptions(now: now))
        #expect(imported.configuration.policy.groups?.first?.disabledInProfiles == ["p"])
        #expect(imported.report.findings(of: .lossy).filter { $0.path.contains("groupsDisabledInProfiles") }.count == 2)
    }
}
