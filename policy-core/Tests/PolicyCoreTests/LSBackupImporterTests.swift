import Foundation
import Testing
@testable import PolicyCore

/// `.lsbackup` import: reading a backup written from the specification, its report, tolerant decoding and what the model cannot carry.
struct LSBackupImporterTests {
    private func data(_ text: String) -> Data { LSBackupFixture.data(text) }
    private func object(_ data: Data) throws -> [String: Any] { try LSBackupFixture.object(data) }
    private func sampleConfiguration() -> Configuration { LSBackupFixture.sampleConfiguration() }
    private let now = LSBackupFixture.now

    @Test("a backup written from the specification decodes and maps to the model")
    func aBackupWrittenFromTheSpecificationDecodesAndMapsToTheModel() throws {
        let result = try LSBackup.import(data(LSBackupFixture.specBackup), options: LSBackupImportOptions(now: now))
        #expect(result.report.versionMismatch == nil)
        #expect(result.document.bundleVersion == 8015)
        #expect(result.document.rules.count == 10)
        #expect(result.report.sourceRuleCount == 10)
        #expect(result.report.carriedRuleCount == 8)
        #expect(result.report.omittedRuleCount == 2)
        let configuration = result.configuration
        try configuration.validate()

        let groups = Dictionary(uniqueKeysWithValues: (configuration.policy.groups ?? []).map { ($0.id, $0) })
        #expect(groups["g-user"]?.name == "My rules")
        #expect(groups["g-user"]?.descriptionText == "Hand-made")
        #expect(groups["bl"]?.isBlocklist == true)
        #expect(groups["bl"]?.disabledDomains == ["ok-ads.example"], "global disabled list applied to the blocklist, lowercased")
        #expect(configuration.profiles.map(\.id) == ["p-home"])
        #expect(configuration.profiles[0].name == "Home")
        #expect(configuration.profiles[0].networks.first?.wifiSSID == "HomeNet")
        #expect(result.defaultProfileID == "p-home")
        #expect(result.users.map(\.uid) == [501])
        #expect(result.users.first?.name == "sam")
        #expect(result.users.first?.ruleCount == 1)
        #expect(result.globalDefaults["allowCommandLineAccess"] == .bool(true))

        let rules = configuration.policy.rules
        let safari = try #require(rules.first { $0.process?.identifyingProperty == "/Applications/Safari.app/Contents/MacOS/Safari" })
        #expect(safari.action == .allow)
        #expect(safari.destination?.kind == .domain)
        #expect(safari.destination?.values == ["apple.com", "icloud.com"])
        #expect(safari.ports?.map { [$0.lower, $0.upper] } == [[80, 80], [443, 443]])
        #expect(safari.transport == .tcp)
        #expect(safari.notes == "browser")
        #expect(safari.groupID == "g-user")
        #expect(safari.direction == .outgoing)
        #expect(safari.userID == nil)
        #expect(safari.id.hasPrefix("lsbackup-"))

        let local = try #require(rules.first { $0.destination?.kind == .localNetwork })
        #expect(local.action == .deny)
        #expect(local.userID == 501)
        #expect(local.direction == .incoming)
        #expect(local.priority == 1)
        #expect(local.enabled == false)
        #expect(local.process?.identifyingProperty == "identifier.ABCDE12345/org.example.tool")
        #expect(local.helper?.path == "/usr/bin/helper")

        let dated = try #require(rules.first { $0.destination?.value == "tracker.example" })
        #expect(dated.action == .ask)
        #expect(dated.lifetime?.kind == .untilDate)
        #expect(dated.lifetime?.deadline == ISO8601DateFormatter().date(from: LSBackupFixture.farFuture))

        let addresses = try #require(rules.first { $0.destination?.kind == .ip })
        #expect(addresses.direction == nil, "direction both is nil")
        #expect(addresses.isApproved == false)
        #expect(addresses.transport == .udp)
        #expect(addresses.profileID == "p-home")
        #expect(addresses.destination?.allValues == ["10.0.0.1-10.0.0.9", "192.0.2.1"])

        let notify = try #require(rules.first { $0.presentation == .notify })
        #expect(notify.notificationCondition == .deniedOnly)
        let trusted = try #require(rules.first { $0.process?.requireTrustedSignature == true })
        #expect(trusted.action == .allow)
        #expect(rules.filter { $0.groupID == "bl" }.count == 2)
        #expect(!(rules.contains { $0.lifetime?.kind == .untilLogout }), "the until-logout rule is swept")
    }

    @Test("the report covers dropped and skipped information")
    func theReportCoversDroppedAndSkippedInformation() throws {
        let report = try LSBackup.import(data(LSBackupFixture.specBackup), options: LSBackupImportOptions(now: now)).report
        func has(_ kind: LSBackupFinding.Kind, _ key: String) -> Bool { report.findings.contains { $0.kind == kind && $0.key == key } }
        #expect(report.findings.contains { $0.kind == .unsupported && $0.key == "remote" && $0.ruleSkipped }, "bpf")
        #expect(report.findings.contains { $0.kind == .sweptTemporary && $0.key == "lifetime" })
        #expect(has(.lossy, "customName"))
        #expect(has(.lossy, "logging"))
        #expect(has(.lossy, "overrideDueToCodeSignatureIssue"))
        #expect(has(.lossy, "hidden"))
        #expect(has(.lossy, "loadFromURL"))
        #expect(has(.lossy, "updateInterval"))
        #expect(has(.lossy, "ruleGroupsToActivate"))
        #expect(has(.lossy, "blocklistStatistics"))
        #expect(has(.lossy, "knownNEs"))
        #expect(has(.lossy, "codeRequirements"))
        #expect(has(.metadata, "lastUsed"))
        #expect(has(.metadata, "factoryID"))
        #expect(has(.metadata, "origin"))
        #expect(has(.metadata, "creationDate"))
        #expect(report.hasLoss)
        #expect(report.unknownKeys.isEmpty, "every key in the fixture is a known key")
        let error = #expect(throws: LSBackupError.self) {
            try LSBackup.import(data(LSBackupFixture.specBackup), options: LSBackupImportOptions(now: now, failOnLoss: true))
        }
        guard case .lossy(let findings)? = error else {
            Issue.record("\(String(describing: error))")
            return
        }
        #expect(!findings.isEmpty)
    }

    @Test("the imported configuration evaluates in the engine")
    func theImportedConfigurationEvaluatesInTheEngine() throws {
        let result = try LSBackup.import(data(LSBackupFixture.specBackup), options: LSBackupImportOptions(now: now))
        var engine = try PolicyEngine(policy: result.configuration.policy)
        func flow(_ name: String) -> Flow {
            var flow = Flow(
                id: "f-\(name)", process: ProcessIdentity(path: "/Applications/Other.app/Contents/MacOS/Other"), userID: 501, direction: .outgoing,
                transport: .tcp, remoteAddress: "203.0.113.9", remotePort: 443, verifiedHostnames: [name], timestamp: now)
            flow.connectName = name
            return flow
        }
        #expect(engine.evaluate(flow("metrics.example")).action == .deny, "blocklist entry")
        #expect(engine.evaluate(flow("ads.example")).action == .deny)
        #expect(engine.evaluate(flow("ok-ads.example")).action == .ask, "the globally disabled blocklist entry no longer blocks")
    }
    @Test("unknown keys are reported by path and fold into one finding per key")
    func unknownKeysAreReportedByPathAndFoldIntoOneFindingPerKey() throws {
        var text = LSBackupFixture.specBackup
        text = text.replacingOccurrences(of: "\"bundleVersion\" : 8015,", with: "\"bundleVersion\" : 8015, \"mysteryTop\": 1,")
        text = text.replacingOccurrences(of: "\"notes\": \"browser\",", with: "\"notes\": \"browser\", \"surpriseRuleKey\": true,")
        text = text.replacingOccurrences(of: "\"userProvidedName\": \"Ads\",", with: "\"userProvidedName\": \"Ads\", \"surpriseGroupKey\": 3,")
        text = text.replacingOccurrences(of: "\"name\": \"Home\",", with: "\"name\": \"Home\", \"surpriseProfileKey\": 3,")
        text = text.replacingOccurrences(of: "{ \"uid\": 501, \"name\": \"sam\" }", with: "{ \"uid\": 501, \"name\": \"sam\", \"surpriseUserKey\": {} }")
        let result = try LSBackup.import(data(text), options: LSBackupImportOptions(now: now))
        #expect(result.report.unknownKeys == ["mysteryTop", "surpriseGroupKey", "surpriseProfileKey", "surpriseRuleKey", "surpriseUserKey"])
        let unknown = result.report.findings(of: .unknownKey)
        #expect(unknown.allSatisfy { $0.isLoss })
        #expect(unknown.first { $0.key == "surpriseRuleKey" }?.path == "rules[0].surpriseRuleKey")
        #expect(unknown.first { $0.key == "mysteryTop" }?.path == "mysteryTop")
        #expect(result.configuration.policy.rules.count == 8, "unknown keys do not stop the import")
        // Many rules with the same unknown key fold into one finding with a count.
        let many =
            "{\"bundleVersion\":8015,\"rules\":["
            + (0..<50).map { "{\"action\":\"deny\",\"owner\":1,\"remote-hosts\":[\"h\($0).example\"],\"zzz\":1}" }.joined(separator: ",") + "]}"
        let folded = try LSBackup.import(data(many), options: LSBackupImportOptions(now: Date())).report.findings(of: .unknownKey)
        #expect(folded.count == 1)
        #expect(folded[0].count == 50)
        #expect(folded[0].path == "rules[0].zzz")
    }

    @Test("a version mismatch is reported and the file is still read")
    func aVersionMismatchIsReportedAndTheFileIsStillRead() throws {
        let older = LSBackupFixture.specBackup.replacingOccurrences(of: "\"bundleVersion\" : 8015", with: "\"bundleVersion\" : 7000")
        let result = try LSBackup.import(data(older), options: LSBackupImportOptions(now: now))
        #expect(result.report.versionMismatch == LSBackupVersionMismatch(found: 7000, expected: 8015))
        let finding = try #require(result.report.findings(of: .versionMismatch).first)
        #expect(finding.key == "bundleVersion")
        #expect(finding.message.contains("7000"))
        #expect(finding.message.contains("older"))
        #expect(!finding.isLoss, "a different build is a warning, the file is still read")
        #expect(result.configuration.policy.rules.count == 8)
        let newer = LSBackupFixture.specBackup.replacingOccurrences(of: "\"bundleVersion\" : 8015", with: "\"bundleVersion\" : 9100")
        let newerResult = try LSBackup.import(data(newer), options: LSBackupImportOptions(now: now))
        #expect(newerResult.report.versionMismatch?.found == 9100)
        #expect(newerResult.report.findings(of: .versionMismatch)[0].message.contains("newer"))
        let missing = LSBackupFixture.specBackup.replacingOccurrences(of: "\"bundleVersion\" : 8015,", with: "")
        let missingResult = try LSBackup.import(data(missing), options: LSBackupImportOptions(now: now))
        #expect(missingResult.report.versionMismatch == LSBackupVersionMismatch(found: nil, expected: 8015))
        #expect(try LSBackup.import(data(LSBackupFixture.specBackup), options: LSBackupImportOptions(now: now)).report.versionMismatch == nil)
        // The report also travels through Codable (the CLI prints it as JSON).
        let reencoded = try JSONDecoder().decode(LSBackupReport.self, from: JSONEncoder().encode(result.report))
        #expect(reencoded == result.report)
    }

    // MARK: Format sniffing and errors

    @Test("tolerant enums and dates are read as the vendor writes them")
    func tolerantEnumsAndDatesAreReadAsTheVendorWritesThem() throws {
        let text = """
            {"bundleVersion": 8015, "rules": [
              {"action": 2, "owner": "anyone", "remote-hosts": "h.example", "direction": 0, "priority": 2, "protocol": 17, "creationDate": \
            "2026-10-01T10:00:00.250Z", "modificationDate": 123.5},
              {"action": "Hide-From-Monitor", "owner": 1, "remote": "any", "priority": "extra-high", "protocol": "icmp"},
              {"action": "PlaySound", "uid": 7, "remote-addresses": "192.0.2.1, 192.0.2.9", "notificationActionCondition": 1, "ports": 53}
            ]}
            """
        let result = try LSBackup.import(data(text), options: LSBackupImportOptions(now: Date()))
        let rules = result.configuration.policy.rules
        #expect(rules.count == 3)
        #expect(rules[0].action == .deny)
        #expect(rules[0].direction == .incoming)
        #expect(rules[0].priority == 2)
        #expect(rules[0].transport == .udp)
        #expect(rules[0].destination?.value == "h.example")
        #expect(rules[1].presentation == .hideFromMonitor)
        #expect(rules[1].priority == 2)
        #expect(rules[1].transport == .icmp)
        #expect(rules[2].presentation == .playSound)
        #expect(rules[2].userID == 7)
        #expect(rules[2].notificationCondition == .allowedOnly)
        #expect(rules[2].destination?.allValues == ["192.0.2.1", "192.0.2.9"])
        #expect(rules[2].ports?.first?.lower == 53)
        #expect(result.report.findings(of: .assumption).isEmpty == false)
        let dates = result.document.rules[0]
        let expectedCreation = ISO8601DateFormatter().date(from: "2026-10-01T10:00:00Z")!.timeIntervalSince1970 + 0.25
        #expect(abs((dates.creationDate?.timeIntervalSince1970 ?? 0) - expectedCreation) <= 0.001)
        #expect(dates.modificationDate == Date(timeIntervalSinceReferenceDate: 123.5))
    }

    @Test("rules the model cannot carry are left out and reported")
    func rulesTheModelCannotCarryAreLeftOutAndReported() throws {
        let text = """
            {"bundleVersion": 8015, "groups": {"g": {"isActive": true}}, "profiles": {"p": {"name": "P"}}, "rules": [
              {"action": "deny", "owner": 1, "remote": "list", "remote-list": {"x": 1}},
              {"action": "deny", "owner": 1, "remote": "mystery"},
              {"action": "deny", "owner": 1, "remote": "any", "profile": "ghost"},
              {"action": "deny", "owner": "me", "remote": "any"},
              {"action": "deny", "owner": 1, "remote": "any", "lifetime": 9},
              {"action": "deny", "owner": 1, "remote": "any", "lifetime": 2},
              {"action": "deny", "owner": 1, "remote": "any", "lifetime": 2, "expiryDate": "2001-01-01T00:00:00Z"},
              {"action": "deny", "owner": 1, "remote-domains": ["bad_domain..example"]},
              {"action": "deny", "owner": 1, "remote": "any", "process": "relative/path"},
              {"action": "deny", "owner": 1, "remote": "any", "ports": "99999"},
              {"action": "deny", "owner": 1, "remote": "any", "protocol": "nonsense"},
              {"action": "frobnicate", "owner": 1, "remote": "any"},
              {"action": "deny", "owner": 1, "remote": "any", "group": "missing"},
              "not an object",
              {"action": "deny", "owner": 1, "remote-hosts": ["dup.example"]},
              {"action": "deny", "owner": 1, "remote-hosts": ["dup.example"]}
            ]}
            """
        let result = try LSBackup.import(data(text), options: LSBackupImportOptions(now: now))
        #expect(result.configuration.policy.rules.count == 2, "the ungrouped-by-missing-group rule and one dup.example")
        #expect(result.report.sourceRuleCount == 15, "the string entry is not a rule")
        let reasons = result.report.findings.filter(\.ruleSkipped).map(\.message).joined(separator: "\n")
        for fragment in [
            "list endpoint", "unknown remote", "ghost", "owner \"me\"", "unknown lifetime", "without an expiry date", "expired", "acceptable hostname",
            "valid executable identifying property", "ports", "unknown protocol", "unknown action"
        ] {
            #expect(reasons.contains(fragment), "missing: \(fragment)\n\(reasons)")
        }
        #expect(result.report.findings.contains { $0.kind == .duplicate })
        #expect(result.report.findings.contains { $0.kind == .lossy && $0.key == "group" })
        #expect(result.report.findings.contains { $0.kind == .wrongType && $0.path == "rules[13]" })
        #expect(result.configuration.policy.rules.first { $0.destination?.kind == .any }?.groupID == nil)
        try result.configuration.validate()
    }

    /// Read without it, a rule for one program or one person would hold for all of them.
    @Test(
        "a rule whose limit cannot be read is left out",
        arguments: [
            #""process": ["/usr/bin/curl"]"#, #""via": 5"#, #""uid": "me""#, #""profile": {"id": "p"}"#, #""group": 1"#, #""disabled": "true""#,
            #""approved": 0"#, #""requiresTrustedSignatureForAnyProcess": 1"#, #""direction": ["incoming"]"#, #""x-openconnection-baseline": "yes""#
        ])
    func aRuleWhoseLimitCannotBeReadIsLeftOut(field: String) throws {
        let limit = field.replacing("x-openconnection-baseline", with: LSBackupKeys.cloneRuleBaseline)
        let text = """
            {"bundleVersion": 8015, "groups": {"g": {"isActive": false}}, "profiles": {"p": {"name": "P"}}, "rules": [
              {"action": "allow", "owner": 1, "remote": "any", \(limit)}, {"action": "deny", "owner": 1, "remote": "any"}
            ]}
            """
        let result = try LSBackup.import(data(text), options: LSBackupImportOptions(now: now))
        #expect(result.configuration.policy.rules.map(\.action) == [.deny])
        #expect(result.report.omittedRuleCount == 1)
        #expect(result.report.findings.contains { $0.ruleSkipped && $0.path == "rules[0]" })
    }

    @Test("a rule with something unreadable that does not limit it is kept")
    func aRuleWithSomethingUnreadableThatDoesNotLimitItIsKept() throws {
        let text = """
            {"bundleVersion": 8015, "rules": [{"action": "deny", "owner": 1, "remote": "any", "notes": 5, "customName": 1, "lastUsed": "x", "hidden": 1}]}
            """
        let result = try LSBackup.import(data(text), options: LSBackupImportOptions(now: now))
        #expect(result.configuration.policy.rules.count == 1)
    }

    @Test("a rule that is listed switched off and switched on is on", arguments: [[true, false], [false, true]])
    func aRuleListedOffAndOnIsOn(disabled: [Bool]) throws {
        let rules = disabled.map { #"{"action": "deny", "owner": 1, "remote-domains": ["a.example"], "disabled": \#($0)}"# }
        let text = #"{"bundleVersion": 8015, "rules": [\#(rules.joined(separator: ","))]}"#
        let result = try LSBackup.import(data(text), options: LSBackupImportOptions(now: now))
        #expect(result.configuration.policy.rules.map { $0.enabled ?? true } == [true])
        #expect(result.report.omittedRuleCount == 1)
    }

    /// The date is written to the disk with the configuration, and one that cannot be read back there loses the whole configuration.
    @Test("a list exception with a date no store can read back is dropped", arguments: ["-70000000000", "-1e300", "1e300", "\"-0218-10-19T00:00:00Z\""])
    func aListExceptionWithADateNoStoreCanReadBackIsDropped(date: String) throws {
        let text = """
            {"bundleVersion": 8015, "groups": {"bl": {"isBlocklist": true, "isActive": true}}, "rules": [
              {"action": "deny", "owner": 1, "remote-domains": ["a.example"], "direction": "both", "group": "bl"}
            ], "\(LSBackupKeys.cloneTopLevel)": {"listExceptions": {"bl": [{"id": "x", "name": "a.example", "expiresAt": \(date)}]}}}
            """
        let result = try LSBackup.import(data(text), options: LSBackupImportOptions(now: now))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        #expect(throws: Never.self) { try decoder.decode(Configuration.self, from: encoder.encode(result.configuration)) }
        #expect(result.configuration.policy.groups?.first?.exceptions == nil)
        #expect(result.report.findings.contains { $0.key == "listExceptions" })
    }

    @Test("a blocklist group with scoped entries becomes an ordinary group")
    func aBlocklistGroupWithScopedEntriesBecomesAnOrdinaryGroup() throws {
        let text = """
            {"bundleVersion": 8015, "groups": {"bl": {"isBlocklist": true, "isActive": true}}, "rules": [
              {"action": "deny", "owner": 1, "remote-domains": ["a.example"], "direction": "both", "group": "bl"},
              {"action": "allow", "owner": 1, "remote-domains": ["b.example"], "direction": "both", "group": "bl", "process": "/usr/bin/curl"}
            ], "disabledDomainsInLists": ["a.example"]}
            """
        let result = try LSBackup.import(data(text), options: LSBackupImportOptions(now: Date()))
        #expect(result.configuration.policy.groups?.first?.isBlocklist == false)
        #expect(result.configuration.policy.groups?.first?.disabledDomains == nil)
        #expect(result.report.findings.contains { $0.kind == .lossy && $0.key == "isBlocklist" })
        #expect(result.report.findings.contains { $0.key == "disabledDomainsInLists" })
        try result.configuration.validate()
    }

    // MARK: Users

    @Test("users are listed and rules are mapped to local users")
    func usersAreListedAndRulesAreMappedToLocalUsers() throws {
        let text = """
            {"bundleVersion": 8015, "users": [{"uid": 501, "name": "a", "fullName": "A A"}, {"uid": 502}], "rules": [
              {"action": "deny", "uid": 501, "remote-hosts": ["a.example"]},
              {"action": "deny", "uid": 501, "remote-hosts": ["a2.example"]},
              {"action": "deny", "uid": 502, "remote-hosts": ["b.example"]},
              {"action": "deny", "uid": 503, "remote-hosts": ["c.example"]},
              {"action": "deny", "owner": 1, "remote-hosts": ["everyone.example"]}
            ]}
            """
        let document = try LSBackup.decode(data(text)).document
        #expect(
            LSBackup.users(in: document) == [
                LSBackupUserSummary(uid: 501, name: "a", fullName: "A A", ruleCount: 2), LSBackupUserSummary(uid: 502, name: nil, fullName: nil, ruleCount: 1),
                LSBackupUserSummary(uid: 503, name: nil, fullName: nil, ruleCount: 1)
            ])
        let identity = try LSBackup.import(data(text), options: LSBackupImportOptions(now: Date()))
        #expect(identity.configuration.policy.rules.compactMap(\.userID).sorted() == [501, 501, 502, 503])
        let mapped = try LSBackup.import(data(text), options: LSBackupImportOptions(userMapping: [501: 1000, 502: 1001], now: Date()))
        #expect(mapped.configuration.policy.rules.map(\.userID).sorted { ($0 ?? 0) < ($1 ?? 0) } == [nil, 1000, 1000, 1001])
        #expect(mapped.report.carriedRuleCount == 4)
        #expect(mapped.report.omittedRuleCount == 1)
        #expect(mapped.report.findings.contains { $0.ruleSkipped && $0.message.contains("user mapping") })
        #expect(!(mapped.report.findings.contains { $0.ruleSkipped && $0.isLoss }), "dropping unmapped users is the user's request, not a loss")
    }

    // MARK: Size

    /// Pins invariants.md M03: each reason a rule is left out has its own finding, including action None, a protocol outside
    /// 1...255, a numeric owner scope with no user ID and an address that is not acceptable.
    @Test("each left-out reason has its own finding")
    func eachLeftOutReasonHasItsOwnFinding() throws {
        let text = """
            {"bundleVersion": 8015, "rules": [
              {"action": 0, "owner": 1, "remote": "any"},
              {"action": "deny", "owner": 1, "remote": "any", "protocol": 300},
              {"action": "deny", "owner": 2, "remote": "any"},
              {"action": "deny", "owner": 1, "remote-addresses": ["300.1.2.3"]},
              {"action": "deny", "owner": 1, "remote": "bpf"},
              {"action": "deny", "owner": 1, "remote-hosts": ["kept.example"]}
            ]}
            """
        let result = try LSBackup.import(data(text), options: LSBackupImportOptions(now: now))
        #expect(result.configuration.policy.rules.compactMap(\.destination?.value) == ["kept.example"])
        let skipped = result.report.findings.filter(\.ruleSkipped)
        #expect(skipped.map(\.count).reduce(0, +) == 5, "\(skipped)")
        for fragment in ["action None", "outside 1...255", "owner scope 2", "not an address or range", "BPF"] {
            #expect(skipped.contains { $0.message.contains(fragment) }, "missing: \(fragment)\n\(skipped)")
        }
        #expect(skipped.allSatisfy { $0.isLoss }, "every left-out rule counts as loss")
        #expect(result.report.omittedRuleCount == 5)
    }

    /// Pins invariants.md M04: of the vendor lifetimes 0 to 5 only Forever and a date that has not passed are restored; an expired
    /// date and every rule bound to a process, login session or boot are reported as swept.
    @Test("only live lifetimes survive the import")
    func onlyLiveLifetimesSurviveTheImport() throws {
        let text = """
            {"bundleVersion": 8015, "rules": [
              {"action": "deny", "owner": 1, "remote-hosts": ["l0.example"], "lifetime": 0},
              {"action": "deny", "owner": 1, "remote-hosts": ["l1.example"], "lifetime": 1},
              {"action": "deny", "owner": 1, "remote-hosts": ["l2.example"], "lifetime": 2, "expiryDate": "\(LSBackupFixture.farFuture)"},
              {"action": "deny", "owner": 1, "remote-hosts": ["l2-expired.example"], "lifetime": 2, "expiryDate": "2001-01-01T00:00:00Z"},
              {"action": "deny", "owner": 1, "remote-hosts": ["l3.example"], "lifetime": 3},
              {"action": "deny", "owner": 1, "remote-hosts": ["l4.example"], "lifetime": 4},
              {"action": "deny", "owner": 1, "remote-hosts": ["l5.example"], "lifetime": 5}
            ]}
            """
        let result = try LSBackup.import(data(text), options: LSBackupImportOptions(now: now))
        let rules = result.configuration.policy.rules
        #expect(rules.compactMap(\.destination?.value) == ["l0.example", "l2.example"])
        #expect(rules[0].lifetime == nil, "Forever is stored as no lifetime")
        #expect(rules[1].lifetime?.kind == .untilDate)
        #expect(rules[1].lifetime?.deadline == ISO8601DateFormatter().date(from: LSBackupFixture.farFuture))
        let swept = result.report.findings(of: .sweptTemporary)
        #expect(swept.map(\.count).reduce(0, +) == 5, "\(swept)")
        #expect(swept.allSatisfy { $0.ruleSkipped })
        for value in [1, 3, 4, 5] { #expect(swept.contains { $0.message.contains("lifetime \(value) (") }, "lifetime \(value)") }
    }
}
