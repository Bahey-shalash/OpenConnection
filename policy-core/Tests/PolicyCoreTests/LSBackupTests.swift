import Foundation
import XCTest
@testable import PolicyCore

/// `.lsbackup` codec tests. The synthetic backup below is written by hand from `private research notes`
/// (not produced by this codec), so reading it checks the reader against the spec rather than against itself.
final class LSBackupTests: XCTestCase {
    static let farFuture = "2999-01-01T00:00:00Z"

    /// A hand-written backup using all 21 top-level keys and every rule key the spec lists.
    static let specBackup = """
        {
          "bundleVersion" : 8015,
          "factoryRuleSetVersion" : 42,
          "rules" : [
            { "action": "allow", "creationDate": "2026-10-01T10:00:00Z", "modificationDate": "2026-10-02T10:00:00Z", "origin": 3, "owner": 1,
              "process": "/Applications/Safari.app/Contents/MacOS/Safari", "remote-domains": ["icloud.com", "apple.com"], "ports": "443,80", "protocol": "tcp",
              "notes": "browser", "group": "g-user", "lastUsed": 123, "useCount": 4 },
            { "action": "deny", "creationDate": "2026-10-01T10:00:00Z", "modificationDate": "2026-10-01T10:00:00Z", "origin": 4, "uid": 501, \
        "remote": "local-net",
              "direction": "incoming", "priority": "high", "disabled": true, "process": "identifier.ABCDE12345/org.example.tool", "via": "/usr/bin/helper" },
            { "action": "ask", "creationDate": "2026-10-01T10:00:00Z", "modificationDate": "2026-10-01T10:00:00Z", "origin": 3, "owner": 1,
              "remote-hosts": ["Tracker.Example"], "lifetime": 2, "expiryDate": "\(farFuture)" },
            { "action": "allow", "creationDate": "2026-10-01T10:00:00Z", "modificationDate": "2026-10-01T10:00:00Z", "origin": 3, "owner": 1, \
        "remote": "any", "lifetime": 4 },
            { "action": "allow", "creationDate": "2026-10-01T10:00:00Z", "modificationDate": "2026-10-01T10:00:00Z", "origin": 2, "owner": 1,
              "remote-addresses": ["192.0.2.1", "10.0.0.1-10.0.0.9"], "direction": "both", "approved": false, "protocol": "udp", "profile": "p-home",
              "factoryID": 7, "factoryHelpText": "Factory rule", "protected": true },
            { "action": "notify", "creationDate": "2026-10-01T10:00:00Z", "modificationDate": "2026-10-01T10:00:00Z", "origin": 3, "owner": 1,
              "remote-domains": ["example.com"], "notificationActionCondition": 2 },
            { "action": "allow", "creationDate": "2026-10-01T10:00:00Z", "modificationDate": "2026-10-01T10:00:00Z", "origin": 3, "owner": 1, "remote": "any",
              "requiresTrustedSignatureForAnyProcess": true, "hidden": true, "customName": "Signed only", "logging": 2, \
        "overrideDueToCodeSignatureIssue": true },
            { "action": "deny", "creationDate": "2026-10-01T10:00:00Z", "modificationDate": "2026-10-01T10:00:00Z", "origin": 3, "owner": 1, "remote": "bpf" },
            { "action": "deny", "creationDate": "2026-10-01T10:00:00Z", "modificationDate": "2026-10-01T10:00:00Z", "origin": 1, "owner": 1, \
        "remote-domains": ["ads.example", "ok-ads.example"], "direction": "both", "group": "bl" },
            { "action": "deny", "creationDate": "2026-10-01T10:00:00Z", "modificationDate": "2026-10-01T10:00:00Z", "origin": 1, "owner": 1, \
        "remote-hosts": ["metrics.example"], "direction": "both", "group": "bl" }
          ],
          "profiles" : { "p-home": { "name": "Home", "ruleGroupsToActivate": ["bl"] } },
          "noProfilePseudoProfile" : { "name": "No Profile" },
          "groups" : {
            "g-user": { "userProvidedName": "My rules", "userProvidedDescription": "Hand-made", "isActive": true, "isBlocklist": false },
            "bl": { "userProvidedName": "Ads", "isActive": true, "isBlocklist": true, "loadFromURL": "https://lists.example/ads.txt", \
        "updateInterval": 86400.0 }
          },
          "networkTriggers" : [ { "profile": "p-home", "wifiSSID": "HomeNet" } ],
          "codeRequirements" : { "org.example.tool": "anchor apple" },
          "lastSeenExecutableByCodeIdentifier" : { "org.example.tool": "/usr/local/bin/tool" },
          "developerTeamNames" : { "ABCDE12345": "Example Inc" },
          "defaultProfile" : "p-home",
          "globalDefaults" : { "defaultRuleLifetimeForCreatingRulesInAlert": -10, "allowCommandLineAccess": true },
          "users" : [ { "uid": 501, "name": "sam" } ],
          "disabledDomainsInLists" : ["OK-ads.example"],
          "disabledHostNamesInLists" : [],
          "disabledIPAddressRangesInLists" : [],
          "statisticsModelCreationDate" : 781000000,
          "blocklistStatistics" : { "abc": { "count": 1 } },
          "knownNEs" : ["com.example.ne"]
        }
        """

    private func data(_ text: String) -> Data { Data(text.utf8) }
    private func canonical(_ configuration: Configuration) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return String(decoding: try encoder.encode(configuration), as: UTF8.self)
    }
    private func object(_ data: Data) throws -> [String: Any] { try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any]) }
    private let now = Date(timeIntervalSince1970: 1_790_000_000)  // 2026-09-21; the fixture's far-future expiry stays live

    // MARK: Keys

    func testKeyListsMatchTheSpec() {
        XCTAssertEqual(LSBackupKeys.topLevel.count, 21)
        XCTAssertEqual(Set(LSBackupKeys.topLevel).count, 21)
        XCTAssertEqual(LSBackupKeys.rule.count, 38)
        XCTAssertEqual(Set(LSBackupKeys.rule).count, 38)
        XCTAssertTrue(Set(LSBackupKeys.backupOnlyRule).isSubset(of: Set(LSBackupKeys.rule)))
        // The spec's "B" column marks 18 keys (not 14).
        XCTAssertEqual(LSBackupKeys.backupOnlyRule.count, 18)
        XCTAssertEqual(LSBackup.writerBundleVersion, 8015)
    }

    // MARK: Reading a backup written from the spec

    func testSpecBackupDecodesAndMaps() throws {
        let result = try LSBackup.import(data(Self.specBackup), options: LSBackupImportOptions(now: now))
        XCTAssertNil(result.report.versionMismatch)
        XCTAssertEqual(result.document.bundleVersion, 8015)
        XCTAssertEqual(result.document.rules.count, 10)
        XCTAssertEqual(result.report.sourceRuleCount, 10)
        XCTAssertEqual(result.report.carriedRuleCount, 8)
        XCTAssertEqual(result.report.omittedRuleCount, 2)
        let configuration = result.configuration
        try configuration.validate()

        let groups = Dictionary(uniqueKeysWithValues: (configuration.policy.groups ?? []).map { ($0.id, $0) })
        XCTAssertEqual(groups["g-user"]?.name, "My rules")
        XCTAssertEqual(groups["g-user"]?.descriptionText, "Hand-made")
        XCTAssertEqual(groups["bl"]?.isBlocklist, true)
        XCTAssertEqual(groups["bl"]?.disabledDomains, ["ok-ads.example"], "global disabled list applied to the blocklist, lowercased")
        XCTAssertEqual(configuration.profiles.map(\.id), ["p-home"])
        XCTAssertEqual(configuration.profiles[0].name, "Home")
        XCTAssertEqual(configuration.profiles[0].networks.first?.wifiSSID, "HomeNet")
        XCTAssertEqual(result.defaultProfileID, "p-home")
        XCTAssertEqual(result.users.map(\.uid), [501])
        XCTAssertEqual(result.users.first?.name, "sam")
        XCTAssertEqual(result.users.first?.ruleCount, 1)
        XCTAssertEqual(result.globalDefaults["allowCommandLineAccess"], .bool(true))

        let rules = configuration.policy.rules
        let safari = try XCTUnwrap(rules.first { $0.process?.identifyingProperty == "/Applications/Safari.app/Contents/MacOS/Safari" })
        XCTAssertEqual(safari.action, .allow)
        XCTAssertEqual(safari.destination?.kind, .domain)
        XCTAssertEqual(safari.destination?.values, ["apple.com", "icloud.com"])
        XCTAssertEqual(safari.ports?.map { [$0.lower, $0.upper] }, [[80, 80], [443, 443]])
        XCTAssertEqual(safari.transport, .tcp)
        XCTAssertEqual(safari.notes, "browser")
        XCTAssertEqual(safari.groupID, "g-user")
        XCTAssertEqual(safari.direction, .outgoing)
        XCTAssertNil(safari.userID)
        XCTAssertTrue(safari.id.hasPrefix("lsbackup-"))

        let local = try XCTUnwrap(rules.first { $0.destination?.kind == .localNetwork })
        XCTAssertEqual(local.action, .deny)
        XCTAssertEqual(local.userID, 501)
        XCTAssertEqual(local.direction, .incoming)
        XCTAssertEqual(local.priority, 1)
        XCTAssertEqual(local.enabled, false)
        XCTAssertEqual(local.process?.identifyingProperty, "identifier.ABCDE12345/org.example.tool")
        XCTAssertEqual(local.helper?.path, "/usr/bin/helper")

        let dated = try XCTUnwrap(rules.first { $0.destination?.value == "tracker.example" })
        XCTAssertEqual(dated.action, .ask)
        XCTAssertEqual(dated.lifetime?.kind, .untilDate)
        XCTAssertEqual(dated.lifetime?.deadline, ISO8601DateFormatter().date(from: Self.farFuture))

        let addresses = try XCTUnwrap(rules.first { $0.destination?.kind == .ip })
        XCTAssertNil(addresses.direction, "direction both is nil")
        XCTAssertEqual(addresses.isApproved, false)
        XCTAssertEqual(addresses.transport, .udp)
        XCTAssertEqual(addresses.profileID, "p-home")
        XCTAssertEqual(addresses.destination?.allValues, ["10.0.0.1-10.0.0.9", "192.0.2.1"])

        let notify = try XCTUnwrap(rules.first { $0.presentation == .notify })
        XCTAssertEqual(notify.notificationCondition, .deniedOnly)
        let trusted = try XCTUnwrap(rules.first { $0.process?.requireTrustedSignature == true })
        XCTAssertEqual(trusted.action, .allow)
        XCTAssertEqual(rules.filter { $0.groupID == "bl" }.count, 2)
        XCTAssertFalse(rules.contains { $0.lifetime?.kind == .untilLogout }, "the until-logout rule is swept")
    }

    func testReportCoversDroppedAndSkippedInformation() throws {
        let report = try LSBackup.import(data(Self.specBackup), options: LSBackupImportOptions(now: now)).report
        func has(_ kind: LSBackupFinding.Kind, _ key: String) -> Bool { report.findings.contains { $0.kind == kind && $0.key == key } }
        XCTAssertTrue(report.findings.contains { $0.kind == .unsupported && $0.key == "remote" && $0.ruleSkipped }, "bpf")
        XCTAssertTrue(report.findings.contains { $0.kind == .sweptTemporary && $0.key == "lifetime" })
        XCTAssertTrue(has(.lossy, "customName"))
        XCTAssertTrue(has(.lossy, "logging"))
        XCTAssertTrue(has(.lossy, "overrideDueToCodeSignatureIssue"))
        XCTAssertTrue(has(.lossy, "hidden"))
        XCTAssertTrue(has(.lossy, "loadFromURL"))
        XCTAssertTrue(has(.lossy, "updateInterval"))
        XCTAssertTrue(has(.lossy, "ruleGroupsToActivate"))
        XCTAssertTrue(has(.lossy, "blocklistStatistics"))
        XCTAssertTrue(has(.lossy, "knownNEs"))
        XCTAssertTrue(has(.lossy, "codeRequirements"))
        XCTAssertTrue(has(.metadata, "lastUsed"))
        XCTAssertTrue(has(.metadata, "factoryID"))
        XCTAssertTrue(has(.metadata, "origin"))
        XCTAssertTrue(has(.metadata, "creationDate"))
        XCTAssertTrue(report.hasLoss)
        XCTAssertTrue(report.unknownKeys.isEmpty, "every key in the fixture is a known key")
        XCTAssertThrowsError(try LSBackup.import(data(Self.specBackup), options: LSBackupImportOptions(now: now, failOnLoss: true))) { error in
            guard case LSBackupError.lossy(let findings) = error else { return XCTFail("\(error)") }
            XCTAssertFalse(findings.isEmpty)
        }
    }

    func testImportedConfigurationEvaluates() throws {
        let result = try LSBackup.import(data(Self.specBackup), options: LSBackupImportOptions(now: now))
        var engine = try PolicyEngine(policy: result.configuration.policy)
        func flow(_ name: String) -> Flow {
            var flow = Flow(
                id: "f-\(name)", process: ProcessIdentity(path: "/Applications/Other.app/Contents/MacOS/Other"), userID: 501, direction: .outgoing,
                transport: .tcp, remoteAddress: "203.0.113.9", remotePort: 443, verifiedHostnames: [name], timestamp: now)
            flow.connectName = name
            return flow
        }
        XCTAssertEqual(engine.evaluate(flow("metrics.example")).action, .deny, "blocklist entry")
        XCTAssertEqual(engine.evaluate(flow("ads.example")).action, .deny)
        XCTAssertEqual(engine.evaluate(flow("ok-ads.example")).action, .ask, "the globally disabled blocklist entry no longer blocks")
    }

    // MARK: Writer format

    private func sampleConfiguration() -> Configuration {
        var web = Rule(id: "r-web", action: .allow, destination: Destination(.domain, "example.com"))
        web.groupID = "mine"
        web.ports = [PortRange(443), PortRange(8000, 8100)]
        web.transport = .tcp
        web.notes = "Web / API"
        web.process = IdentityPattern(path: "/Applications/Example.app/Contents/MacOS/Example")
        web.lifetime = Lifetime(.untilDate, deadline: Date(timeIntervalSince1970: 1_900_000_000))
        var user = Rule(id: "r-user", action: .deny, priority: 1, destination: Destination(.cidr, "10.0.0.0/8"))
        user.userID = 501
        user.direction = .incoming
        user.enabled = false
        user.profileID = "home"
        user.helper = IdentityPattern(codeIdentifier: "org.example.helper", teamIdentifier: "ABCDE12345")
        var other = Rule(id: "r-proto", action: .ask, destination: Destination(.localNetwork))
        other.transport = .other
        other.protocolNumber = 47
        other.isApproved = false
        var hosts = Rule(id: "r-hosts", action: .allow, destination: Destination(.host))
        hosts.destination?.values = ["a.example", "b.example"]
        hosts.direction = .outgoing
        var notify = Rule(id: "r-notify", action: .allow, destination: Destination(.domain, "example.org"))
        notify.presentation = .notify
        notify.notificationCondition = .allowedOnly
        var legacy = Rule(id: "r-legacy", action: .allow, destination: Destination(.domain, "legacy.example"))
        legacy.hideFromMonitor = true
        legacy.playSound = true
        var list = Rule(id: "bl-1", action: .deny, destination: Destination(.domain, "ads.example"))
        list.groupID = "ads"
        let groups = [
            RuleGroup(id: "mine", name: "Mine", descriptionText: "Mine, mine"),
            RuleGroup(id: "ads", isBlocklist: true, name: "Ads", disabledDomains: ["off.example"])
        ]
        var policy = Policy(rules: [web, user, other, hosts, notify, legacy, list], groups: groups, mode: .silentDeny)
        policy.localNetworkAddresses = ["100.64.0.0/10"]
        return Configuration(
            policy: policy,
            profiles: [
                Profile(
                    id: "home", name: "Home", mode: .silentAllow, priority: 4, networks: [NetworkMatch(wifiSSID: "HomeNet"), NetworkMatch(interfaceName: "en7")]
                )
            ])
    }

    func testWriterFormatFollowsTheSpec() throws {
        let exported = try LSBackup.export(sampleConfiguration(), options: LSBackupExportOptions(exportDate: Date(timeIntervalSince1970: 1_790_000_000)))
        let text = String(decoding: exported.data, as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("{\n  \""), "pretty printed")
        XCTAssertFalse(text.contains("\\/"), "slashes are not escaped")
        XCTAssertTrue(text.contains("\"/Applications/Example.app/Contents/MacOS/Example\""))
        XCTAssertTrue(text.contains("\"Web / API\""))
        XCTAssertTrue(text.contains("\"expiryDate\" : \"2030-03-17T17:46:40Z\""), "ISO 8601 date, whole seconds, UTC")
        XCTAssertEqual(LSBackup.sniff(exported.data), .json)

        let top = try object(exported.data)
        let expectedTop = Set(LSBackupKeys.topLevel).subtracting([
            "defaultProfile", "statisticsModelCreationDate", "blocklistStatistics", "massDeploymentLicenseKey", "massDeploymentLicenseOwner"
        ])
        XCTAssertEqual(Set(top.keys), expectedTop, "19 keys: the optional ones and the decode-only ones are absent")
        XCTAssertEqual(top["bundleVersion"] as? Int, 8015)
        let rules = try XCTUnwrap(top["rules"] as? [[String: Any]])
        XCTAssertEqual(rules.count, 9, "7 rules plus the hide and sound entries of the legacy flags")
        for rule in rules {
            XCTAssertTrue(Set(rule.keys).isSubset(of: Set(LSBackupKeys.rule)), "only spec keys: \(rule.keys)")
            XCTAssertNotNil(rule["creationDate"])
            XCTAssertNotNil(rule["modificationDate"])
            XCTAssertNotNil(rule["origin"])
            XCTAssertNotNil(rule["action"])
        }
        let byAction = Dictionary(grouping: rules, by: { $0["action"] as? String ?? "?" })
        XCTAssertEqual(Set(byAction.keys), ["allow", "deny", "ask", "notify", "hide-from-monitor", "play-sound"])
        let web = try XCTUnwrap(rules.first { ($0["remote-domains"] as? [String]) == ["example.com"] && $0["process"] != nil })
        XCTAssertEqual(web["ports"] as? String, "443,8000-8100")
        XCTAssertEqual(web["protocol"] as? String, "tcp")
        XCTAssertEqual(web["lifetime"] as? Int, 2)
        XCTAssertEqual(web["direction"] as? String, "both", "no direction means both")
        XCTAssertNil(web["priority"])
        XCTAssertNil(try XCTUnwrap(rules.first { ($0["remote-hosts"] as? [String]) == ["a.example", "b.example"] })["direction"], "outgoing is omitted")
        XCTAssertNil(web["disabled"])
        XCTAssertNil(web["approved"])
        XCTAssertEqual(web["owner"] as? Int, 1)
        XCTAssertEqual(web["group"] as? String, "mine")
        XCTAssertNil(web["uid"])
        let user = try XCTUnwrap(rules.first { $0["uid"] as? Int == 501 })
        XCTAssertEqual(user["direction"] as? String, "incoming")
        XCTAssertEqual(user["priority"] as? String, "high")
        XCTAssertEqual(user["disabled"] as? Bool, true)
        XCTAssertEqual(user["remote-addresses"] as? [String], ["10.0.0.0-10.255.255.255"])
        XCTAssertEqual(user["via"] as? String, "identifier.ABCDE12345/org.example.helper")
        XCTAssertNil(user["owner"])
        XCTAssertEqual(user["profile"] as? String, "home")
        let proto = try XCTUnwrap(rules.first { $0["remote"] as? String == "local-net" })
        XCTAssertEqual(proto["protocol"] as? String, "47", "decimal string for other protocols")
        XCTAssertEqual(proto["approved"] as? Bool, false)
        XCTAssertEqual(proto["direction"] as? String, "both")
        let notify = try XCTUnwrap(byAction["notify"]?.first)
        XCTAssertEqual(notify["notificationActionCondition"] as? Int, 1)
        let groups = try XCTUnwrap(top["groups"] as? [String: [String: Any]])
        XCTAssertEqual(groups["mine"]?["userProvidedName"] as? String, "Mine")
        XCTAssertEqual(groups["ads"]?["isBlocklist"] as? Bool, true)
        XCTAssertEqual(top["disabledDomainsInLists"] as? [String], ["off.example"])
        XCTAssertEqual((top["users"] as? [[String: Any]])?.compactMap { $0["uid"] as? Int }, [501])
        XCTAssertNil(top["x-openconnection"], "clone extensions are off by default")
        XCTAssertEqual((top["networkTriggers"] as? [[String: Any]])?.count, 2)
    }

    func testSortedKeysAndByteStability() throws {
        let exported = try LSBackup.export(sampleConfiguration(), options: LSBackupExportOptions(exportDate: Date(timeIntervalSince1970: 1_790_000_000)))
        let text = String(decoding: exported.data, as: UTF8.self)
        let tops = [
            "bundleVersion", "disabledDomainsInLists", "factoryRuleSetVersion", "globalDefaults", "groups", "knownNEs", "networkTriggers",
            "noProfilePseudoProfile", "profiles", "rules", "users"
        ]
        var last = text.startIndex
        for key in tops {
            let range = try XCTUnwrap(text.range(of: "\n  \"\(key)\" : ", range: last..<text.endIndex), "key \(key) in sorted order")
            last = range.upperBound
        }
        let decoded = try LSBackup.decode(exported.data).document
        XCTAssertEqual(try LSBackup.encode(decoded), exported.data, "decode then encode reproduces the bytes")
        XCTAssertEqual(
            try LSBackup.export(sampleConfiguration(), options: LSBackupExportOptions(exportDate: Date(timeIntervalSince1970: 1_790_000_000))).data,
            exported.data, "deterministic")
    }

    // MARK: Round trips

    func testRoundTripWithCloneExtensionsIsLossless() throws {
        var config = sampleConfiguration()
        // Use the canonical forms the importer produces (property strings for processes, ranges for CIDR), so equality is exact.
        config.policy.rules[0].process = {
            var p = IdentityPattern(path: "/Applications/Example.app/Contents/MacOS/Example")
            p.identifyingProperty = p.path
            return p
        }()
        config.policy.rules[1].destination = Destination(.ip)
        config.policy.rules[1].destination?.values = ["10.0.0.0-10.255.255.255"]
        config.policy.rules[1].helper = {
            var p = IdentityPattern()
            p.identifyingProperty = "identifier.ABCDE12345/org.example.helper"
            return p
        }()
        config.policy.filterEnabled = false
        config.policy.broadcastAddresses = ["192.0.2.255"]
        config.policy.rules[1].requiresLocalIdentityBaseline = true
        let exported = try LSBackup.export(
            config, options: LSBackupExportOptions(exportDate: Date(timeIntervalSince1970: 1_790_000_000), includeCloneExtensions: true))
        XCTAssertFalse(exported.report.hasLoss, "\(exported.report.lossFindings)")
        let imported = try LSBackup.import(exported.data, options: LSBackupImportOptions(now: Date(timeIntervalSince1970: 1_790_000_000)))
        // The legacy hide/sound flags come back as two separate presentation rules; every other rule is identical.
        let encode: (Rule) throws -> String = { rule in
            let e = JSONEncoder()
            e.outputFormatting = [.sortedKeys]
            e.dateEncodingStrategy = .iso8601
            return String(decoding: try e.encode(rule), as: UTF8.self)
        }
        let got = Dictionary(uniqueKeysWithValues: try imported.configuration.policy.rules.map { ($0.id, try encode($0)) })
        for rule in config.policy.rules where rule.id != "r-legacy" { XCTAssertEqual(got[rule.id], try encode(rule), "rule \(rule.id)") }
        XCTAssertEqual(imported.configuration.policy.rules.count, config.policy.rules.count + 2)
        XCTAssertEqual(imported.configuration.policy.rules.filter { $0.presentation == .hideFromMonitor || $0.presentation == .playSound }.count, 2)
        XCTAssertEqual(imported.configuration.policy.mode, .silentDeny)
        XCTAssertEqual(imported.configuration.policy.filterEnabled, false)
        XCTAssertEqual(imported.configuration.policy.localNetworkAddresses, ["100.64.0.0/10"])
        XCTAssertEqual(imported.configuration.policy.broadcastAddresses, ["192.0.2.255"])
        XCTAssertEqual(imported.configuration.profiles.map(\.id), ["home"])
        XCTAssertEqual(imported.configuration.profiles[0].mode, .silentAllow)
        XCTAssertEqual(imported.configuration.profiles[0].priority, 4)
        XCTAssertEqual(imported.configuration.profiles[0].networks.count, 2)
        let groups = Dictionary(uniqueKeysWithValues: (imported.configuration.policy.groups ?? []).map { ($0.id, $0) })
        XCTAssertEqual(groups["ads"]?.isBlocklist, true)
        XCTAssertEqual(groups["ads"]?.disabledDomains, ["off.example"])
        XCTAssertEqual(groups["mine"]?.descriptionText, "Mine, mine")
    }

    func testRoundTripWithoutExtensionsKeepsRulesAndReportsTheRest() throws {
        let config = sampleConfiguration()
        let exported = try LSBackup.export(config, options: LSBackupExportOptions(exportDate: Date(timeIntervalSince1970: 1_790_000_000)))
        func has(_ key: String) -> Bool { exported.report.findings.contains { $0.kind == .lossy && $0.key == key } }
        XCTAssertTrue(has("mode"), "operation mode has no key")
        XCTAssertTrue(has("priority"))
        XCTAssertTrue(has("localNetworkAddresses"))
        let imported = try LSBackup.import(exported.data, options: LSBackupImportOptions(now: Date(timeIntervalSince1970: 1_790_000_000)))
        XCTAssertEqual(imported.configuration.policy.rules.count, config.policy.rules.count + 2)
        XCTAssertEqual(imported.configuration.policy.mode, .interactive)
        XCTAssertEqual(imported.configuration.profiles[0].mode, .interactive)
        // Rules are the same up to ID.
        let web = try XCTUnwrap(imported.configuration.policy.rules.first { $0.destination?.value == "example.com" })
        XCTAssertEqual(web.ports?.count, 2)
        XCTAssertEqual(web.notes, "Web / API")
        XCTAssertEqual(web.lifetime?.deadline, Date(timeIntervalSince1970: 1_900_000_000))
        let cidr = try XCTUnwrap(imported.configuration.policy.rules.first { $0.userID == 501 })
        XCTAssertEqual(cidr.destination?.kind, .ip)
        XCTAssertEqual(cidr.destination?.allValues, ["10.0.0.0-10.255.255.255"])
        XCTAssertEqual(cidr.profileID, "home")
        XCTAssertTrue(imported.configuration.policy.rules.allSatisfy { $0.id.hasPrefix("lsbackup-") })
        // Importing the same bytes twice gives the same IDs.
        XCTAssertEqual(
            imported.configuration.policy.rules.map(\.id),
            try LSBackup.import(exported.data, options: LSBackupImportOptions(now: Date(timeIntervalSince1970: 1_790_000_000))).configuration.policy.rules.map(
                \.id))
    }

    // MARK: Export omissions

    func testExportOmitsRulesThatCannotBeStated() throws {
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
        XCTAssertEqual(exported.report.sourceRuleCount, 9)
        XCTAssertEqual(exported.report.omittedRuleCount, 6)
        XCTAssertEqual(exported.report.carriedRuleCount, 3)
        XCTAssertEqual(
            Set(exported.report.findings(of: .omittedRule).map(\.path)),
            ["rule once", "rule bpf", "rule baseline", "rule trusted-path", "rule trusted-deny", "rule priority"])
        XCTAssertTrue(exported.report.findings.contains { $0.kind == .lossy && $0.key == "lifetime" }, "a token lifetime is written without its token")
        XCTAssertTrue(exported.report.findings.contains { $0.kind == .normalized && $0.key == "ports" })
        let written = try XCTUnwrap(try object(exported.data)["rules"] as? [[String: Any]])
        XCTAssertEqual(written.count, 3)
        XCTAssertEqual(written.first { $0["requiresTrustedSignatureForAnyProcess"] != nil }?["requiresTrustedSignatureForAnyProcess"] as? Bool, true)
        XCTAssertEqual(written.first { $0["lifetime"] != nil }?["lifetime"] as? Int, 4)
        XCTAssertNil(written.first { $0["ports"] != nil })
        XCTAssertThrowsError(
            try LSBackup.export(Configuration(policy: Policy(rules: rules)), options: LSBackupExportOptions(exportDate: Date(), failOnLoss: true)))
        // Baseline survives with clone extensions on.
        let withExtensions = try LSBackup.export(
            Configuration(policy: Policy(rules: [rule("baseline") { $0.requiresLocalIdentityBaseline = true }])),
            options: LSBackupExportOptions(exportDate: Date(), includeCloneExtensions: true))
        XCTAssertEqual(withExtensions.report.omittedRuleCount, 0)
        let back = try LSBackup.import(withExtensions.data, options: LSBackupImportOptions(now: Date()))
        XCTAssertEqual(back.configuration.policy.rules.first?.requiresLocalIdentityBaseline, true)
        XCTAssertEqual(back.configuration.policy.rules.first?.id, "baseline")
    }

    func testIdentifyingPropertiesAreWrittenAsTheyAre() throws {
        var path = Rule(id: "p", action: .allow)
        path.process = IdentityPattern()
        path.process?.identifyingProperty = "path.Applications/Example.app/Contents/MacOS/Example"
        var group = Rule(id: "g", action: .deny)
        group.process = IdentityPattern()
        group.process?.identifyingProperty = "appGroup.macOS"
        let exported = try LSBackup.export(Configuration(policy: Policy(rules: [path, group])), options: LSBackupExportOptions(exportDate: Date()))
        let rules = try XCTUnwrap(try object(exported.data)["rules"] as? [[String: Any]])
        XCTAssertEqual(Set(rules.compactMap { $0["process"] as? String }), ["path.Applications/Example.app/Contents/MacOS/Example", "appGroup.macOS"])
        let back = try LSBackup.import(exported.data, options: LSBackupImportOptions(now: Date()))
        XCTAssertEqual(
            Set(back.configuration.policy.rules.compactMap { $0.process?.identifyingProperty }),
            ["path.Applications/Example.app/Contents/MacOS/Example", "appGroup.macOS"])
    }

    // MARK: Unknown keys and versions

    func testUnknownKeysAreReported() throws {
        var text = Self.specBackup
        text = text.replacingOccurrences(of: "\"bundleVersion\" : 8015,", with: "\"bundleVersion\" : 8015, \"mysteryTop\": 1,")
        text = text.replacingOccurrences(of: "\"notes\": \"browser\",", with: "\"notes\": \"browser\", \"surpriseRuleKey\": true,")
        text = text.replacingOccurrences(of: "\"userProvidedName\": \"Ads\",", with: "\"userProvidedName\": \"Ads\", \"surpriseGroupKey\": 3,")
        text = text.replacingOccurrences(of: "\"name\": \"Home\",", with: "\"name\": \"Home\", \"surpriseProfileKey\": 3,")
        text = text.replacingOccurrences(of: "{ \"uid\": 501, \"name\": \"sam\" }", with: "{ \"uid\": 501, \"name\": \"sam\", \"surpriseUserKey\": {} }")
        let result = try LSBackup.import(data(text), options: LSBackupImportOptions(now: now))
        XCTAssertEqual(result.report.unknownKeys, ["mysteryTop", "surpriseGroupKey", "surpriseProfileKey", "surpriseRuleKey", "surpriseUserKey"])
        let unknown = result.report.findings(of: .unknownKey)
        XCTAssertTrue(unknown.allSatisfy(\.isLoss))
        XCTAssertEqual(unknown.first { $0.key == "surpriseRuleKey" }?.path, "rules[0].surpriseRuleKey")
        XCTAssertEqual(unknown.first { $0.key == "mysteryTop" }?.path, "mysteryTop")
        XCTAssertEqual(result.configuration.policy.rules.count, 8, "unknown keys do not stop the import")
        // Many rules with the same unknown key fold into one finding with a count.
        let many =
            "{\"bundleVersion\":8015,\"rules\":["
            + (0..<50).map { "{\"action\":\"deny\",\"owner\":1,\"remote-hosts\":[\"h\($0).example\"],\"zzz\":1}" }.joined(separator: ",") + "]}"
        let folded = try LSBackup.import(data(many), options: LSBackupImportOptions(now: Date())).report.findings(of: .unknownKey)
        XCTAssertEqual(folded.count, 1)
        XCTAssertEqual(folded[0].count, 50)
        XCTAssertEqual(folded[0].path, "rules[0].zzz")
    }

    func testVersionMismatchIsReported() throws {
        let older = Self.specBackup.replacingOccurrences(of: "\"bundleVersion\" : 8015", with: "\"bundleVersion\" : 7000")
        let result = try LSBackup.import(data(older), options: LSBackupImportOptions(now: now))
        XCTAssertEqual(result.report.versionMismatch, LSBackupVersionMismatch(found: 7000, expected: 8015))
        let finding = try XCTUnwrap(result.report.findings(of: .versionMismatch).first)
        XCTAssertEqual(finding.key, "bundleVersion")
        XCTAssertTrue(finding.message.contains("7000"))
        XCTAssertTrue(finding.message.contains("older"))
        XCTAssertFalse(finding.isLoss, "a different build is a warning, the file is still read")
        XCTAssertEqual(result.configuration.policy.rules.count, 8)
        let newer = Self.specBackup.replacingOccurrences(of: "\"bundleVersion\" : 8015", with: "\"bundleVersion\" : 9100")
        let newerResult = try LSBackup.import(data(newer), options: LSBackupImportOptions(now: now))
        XCTAssertEqual(newerResult.report.versionMismatch?.found, 9100)
        XCTAssertTrue(newerResult.report.findings(of: .versionMismatch)[0].message.contains("newer"))
        let missing = Self.specBackup.replacingOccurrences(of: "\"bundleVersion\" : 8015,", with: "")
        let missingResult = try LSBackup.import(data(missing), options: LSBackupImportOptions(now: now))
        XCTAssertEqual(missingResult.report.versionMismatch, LSBackupVersionMismatch(found: nil, expected: 8015))
        XCTAssertNil(try LSBackup.import(data(Self.specBackup), options: LSBackupImportOptions(now: now)).report.versionMismatch)
        // The report also travels through Codable (the CLI prints it as JSON).
        let reencoded = try JSONDecoder().decode(LSBackupReport.self, from: JSONEncoder().encode(result.report))
        XCTAssertEqual(reencoded, result.report)
    }

    // MARK: Format sniffing and errors

    func testFormatSniffingFollowsTheDaemonLoader() {
        XCTAssertEqual(LSBackup.sniff(data("{}")), .json)
        XCTAssertEqual(LSBackup.sniff(data("ODREPLOG.0000000" + "xxxxxxxxxx")), .replicatedLog)
        XCTAssertEqual(LSBackup.sniff(data("ODREPLOG.0000000")), .unknown, "the loader needs more than 21 bytes")
        XCTAssertEqual(LSBackup.sniff(data("LTSN....")), .legacy)
        XCTAssertEqual(LSBackup.sniff(data("0123456789abcdefbplist00")), .legacy)
        XCTAssertEqual(LSBackup.sniff(data("<?xml version=\"1.0\"?>")), .unknown)
        XCTAssertEqual(LSBackup.sniff(Data()), .unknown)
        for (input, word) in [
            ("ODREPLOG.0000000xxxxxxxxxxxxx", "replicated-log"), ("LTSN....", "legacy"), ("<xml/>", "Unknown file format"), ("[1,2]", "Unknown file format")
        ] {
            XCTAssertThrowsError(try LSBackup.decode(data(input))) { XCTAssertTrue("\($0)".contains(word), "\(input): \($0)") }
        }
        XCTAssertThrowsError(try LSBackup.decode(data("{\"a\": 1}"))) { XCTAssertTrue("\($0)".contains("none of the keys")) }
        XCTAssertThrowsError(try LSBackup.decode(data("{\"rules\": [}"))) { XCTAssertTrue("\($0)".contains("not valid JSON")) }
        XCTAssertThrowsError(try LSBackup.decode(data("{\"rules\": [], \"rules\": []}")), "duplicate keys are refused")
    }

    // MARK: Tolerant decoding

    func testTolerantEnumsAndDates() throws {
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
        XCTAssertEqual(rules.count, 3)
        XCTAssertEqual(rules[0].action, .deny)
        XCTAssertEqual(rules[0].direction, .incoming)
        XCTAssertEqual(rules[0].priority, 2)
        XCTAssertEqual(rules[0].transport, .udp)
        XCTAssertEqual(rules[0].destination?.value, "h.example")
        XCTAssertEqual(rules[1].presentation, .hideFromMonitor)
        XCTAssertEqual(rules[1].priority, 2)
        XCTAssertEqual(rules[1].transport, .icmp)
        XCTAssertEqual(rules[2].presentation, .playSound)
        XCTAssertEqual(rules[2].userID, 7)
        XCTAssertEqual(rules[2].notificationCondition, .allowedOnly)
        XCTAssertEqual(rules[2].destination?.allValues, ["192.0.2.1", "192.0.2.9"])
        XCTAssertEqual(rules[2].ports?.first?.lower, 53)
        XCTAssertEqual(result.report.findings(of: .assumption).isEmpty, false)
        let dates = result.document.rules[0]
        XCTAssertEqual(
            dates.creationDate?.timeIntervalSince1970 ?? 0, ISO8601DateFormatter().date(from: "2026-10-01T10:00:00Z")!.timeIntervalSince1970 + 0.25,
            accuracy: 0.001)
        XCTAssertEqual(dates.modificationDate, Date(timeIntervalSinceReferenceDate: 123.5))
    }

    func testRulesTheModelCannotCarryAreLeftOutAndReported() throws {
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
        XCTAssertEqual(result.configuration.policy.rules.count, 2, "the ungrouped-by-missing-group rule and one dup.example")
        XCTAssertEqual(result.report.sourceRuleCount, 15, "the string entry is not a rule")
        let reasons = result.report.findings.filter(\.ruleSkipped).map(\.message).joined(separator: "\n")
        for fragment in [
            "list endpoint", "unknown remote", "ghost", "owner \"me\"", "unknown lifetime", "without an expiry date", "expired", "acceptable hostname",
            "valid executable identifying property", "ports", "unknown protocol", "unknown action"
        ] {
            XCTAssertTrue(reasons.contains(fragment), "missing: \(fragment)\n\(reasons)")
        }
        XCTAssertTrue(result.report.findings.contains { $0.kind == .duplicate })
        XCTAssertTrue(result.report.findings.contains { $0.kind == .lossy && $0.key == "group" })
        XCTAssertTrue(result.report.findings.contains { $0.kind == .wrongType && $0.path == "rules[13]" })
        XCTAssertEqual(result.configuration.policy.rules.first { $0.destination?.kind == .any }?.groupID, nil)
        try result.configuration.validate()
    }

    func testBlocklistGroupWithScopedEntriesBecomesAnOrdinaryGroup() throws {
        let text = """
            {"bundleVersion": 8015, "groups": {"bl": {"isBlocklist": true, "isActive": true}}, "rules": [
              {"action": "deny", "owner": 1, "remote-domains": ["a.example"], "direction": "both", "group": "bl"},
              {"action": "allow", "owner": 1, "remote-domains": ["b.example"], "direction": "both", "group": "bl", "process": "/usr/bin/curl"}
            ], "disabledDomainsInLists": ["a.example"]}
            """
        let result = try LSBackup.import(data(text), options: LSBackupImportOptions(now: Date()))
        XCTAssertEqual(result.configuration.policy.groups?.first?.isBlocklist, false)
        XCTAssertNil(result.configuration.policy.groups?.first?.disabledDomains)
        XCTAssertTrue(result.report.findings.contains { $0.kind == .lossy && $0.key == "isBlocklist" })
        XCTAssertTrue(result.report.findings.contains { $0.key == "disabledDomainsInLists" })
        try result.configuration.validate()
    }

    // MARK: Users

    func testUserMappingAndListing() throws {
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
        XCTAssertEqual(
            LSBackup.users(in: document),
            [
                LSBackupUserSummary(uid: 501, name: "a", fullName: "A A", ruleCount: 2), LSBackupUserSummary(uid: 502, name: nil, fullName: nil, ruleCount: 1),
                LSBackupUserSummary(uid: 503, name: nil, fullName: nil, ruleCount: 1)
            ])
        let identity = try LSBackup.import(data(text), options: LSBackupImportOptions(now: Date()))
        XCTAssertEqual(identity.configuration.policy.rules.compactMap(\.userID).sorted(), [501, 501, 502, 503])
        let mapped = try LSBackup.import(data(text), options: LSBackupImportOptions(userMapping: [501: 1000, 502: 1001], now: Date()))
        XCTAssertEqual(mapped.configuration.policy.rules.map(\.userID).sorted { ($0 ?? 0) < ($1 ?? 0) }, [nil, 1000, 1000, 1001])
        XCTAssertEqual(mapped.report.carriedRuleCount, 4)
        XCTAssertEqual(mapped.report.omittedRuleCount, 1)
        XCTAssertTrue(mapped.report.findings.contains { $0.ruleSkipped && $0.message.contains("user mapping") })
        XCTAssertFalse(mapped.report.findings.contains { $0.ruleSkipped && $0.isLoss }, "dropping unmapped users is the user's request, not a loss")
    }

    // MARK: Size

    func testLargeBlocklistRoundTrip() throws {
        let entries = 20_000
        let rules = (0..<entries).map { index -> Rule in
            var r = Rule(id: "bl-\(index)", action: .deny, destination: Destination(.domain, "d\(index).tracker.example"))
            r.groupID = "ads"
            return r
        }
        let config = Configuration(policy: Policy(rules: rules, groups: [RuleGroup(id: "ads", isBlocklist: true, name: "Ads")]))
        let start = Date()
        let exported = try LSBackup.export(config, options: LSBackupExportOptions(exportDate: Date()))
        let imported = try LSBackup.import(exported.data, options: LSBackupImportOptions(now: Date()))
        XCTAssertEqual(imported.configuration.policy.rules.count, entries)
        XCTAssertEqual(imported.configuration.policy.groups?.first?.isBlocklist, true)
        XCTAssertLessThan(Date().timeIntervalSince(start), 60)
    }

    // MARK: Characterization (wave 2)

    /// Pins invariants.md M03: each reason a rule is left out has its own finding, including action None, a protocol outside
    /// 1...255, a numeric owner scope with no user ID and an address that is not acceptable.
    func testEachLeftOutReasonHasItsOwnFinding() throws {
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
        XCTAssertEqual(result.configuration.policy.rules.compactMap(\.destination?.value), ["kept.example"])
        let skipped = result.report.findings.filter(\.ruleSkipped)
        XCTAssertEqual(skipped.map(\.count).reduce(0, +), 5, "\(skipped)")
        for fragment in ["action None", "outside 1...255", "owner scope 2", "not an address or range", "BPF"] {
            XCTAssertTrue(skipped.contains { $0.message.contains(fragment) }, "missing: \(fragment)\n\(skipped)")
        }
        XCTAssertTrue(skipped.allSatisfy(\.isLoss), "every left-out rule counts as loss")
        XCTAssertEqual(result.report.omittedRuleCount, 5)
    }

    /// Pins invariants.md M04: of the vendor lifetimes 0 to 5 only Forever and a date that has not passed are restored; an expired
    /// date and every rule bound to a process, login session or boot are reported as swept.
    func testOnlyLiveLifetimesSurviveTheImport() throws {
        let text = """
            {"bundleVersion": 8015, "rules": [
              {"action": "deny", "owner": 1, "remote-hosts": ["l0.example"], "lifetime": 0},
              {"action": "deny", "owner": 1, "remote-hosts": ["l1.example"], "lifetime": 1},
              {"action": "deny", "owner": 1, "remote-hosts": ["l2.example"], "lifetime": 2, "expiryDate": "\(Self.farFuture)"},
              {"action": "deny", "owner": 1, "remote-hosts": ["l2-expired.example"], "lifetime": 2, "expiryDate": "2001-01-01T00:00:00Z"},
              {"action": "deny", "owner": 1, "remote-hosts": ["l3.example"], "lifetime": 3},
              {"action": "deny", "owner": 1, "remote-hosts": ["l4.example"], "lifetime": 4},
              {"action": "deny", "owner": 1, "remote-hosts": ["l5.example"], "lifetime": 5}
            ]}
            """
        let result = try LSBackup.import(data(text), options: LSBackupImportOptions(now: now))
        let rules = result.configuration.policy.rules
        XCTAssertEqual(rules.compactMap(\.destination?.value), ["l0.example", "l2.example"])
        XCTAssertNil(rules[0].lifetime, "Forever is stored as no lifetime")
        XCTAssertEqual(rules[1].lifetime?.kind, .untilDate)
        XCTAssertEqual(rules[1].lifetime?.deadline, ISO8601DateFormatter().date(from: Self.farFuture))
        let swept = result.report.findings(of: .sweptTemporary)
        XCTAssertEqual(swept.map(\.count).reduce(0, +), 5, "\(swept)")
        XCTAssertTrue(swept.allSatisfy(\.ruleSkipped))
        for value in [1, 3, 4, 5] { XCTAssertTrue(swept.contains { $0.message.contains("lifetime \(value) (") }, "lifetime \(value)") }
    }

    /// Pins invariants.md K14 (BUG-CORE-04): a group switched off for a profile is still off there after a lossless
    /// export and restore.
    func testGroupSwitchedOffForAProfileSurvivesALosslessRoundTrip() throws {
        var entry = Rule(id: "telemetry", action: .deny, destination: Destination(.domain, "telemetry.example"))
        entry.groupID = "list"
        var list = RuleGroup(id: "list", isBlocklist: true, name: "Telemetry")
        list.disabledInProfiles = ["work"]
        let configuration = Configuration(policy: Policy(rules: [entry], groups: [list]), profiles: [Profile(id: "work", name: "Work")])
        let exported = try LSBackup.export(configuration, options: LSBackupExportOptions(exportDate: now, includeCloneExtensions: true))
        let restored = try LSBackup.import(exported.data, options: LSBackupImportOptions(now: now))
        XCTAssertEqual(restored.configuration.policy.rules.map(\.id), ["telemetry"])
        XCTAssertEqual(restored.configuration.policy.groups?.first?.disabledInProfiles, ["work"])
        XCTAssertTrue(exported.report.findings(of: .lossy).isEmpty, "\(exported.report.findings)")
        let effective = try restored.configuration.policy(forProfile: "work")
        XCTAssertEqual(effective.groups?.first?.enabled, false, "the list is still off in Work")
    }

    /// BUG-CORE-04: a default export has no key for it, so the group's profiles are reported as loss; a profile the backup does not
    /// have, or a group it does not have, is dropped from the extension with a finding.
    func testGroupSwitchedOffForAProfileIsReportedWithoutTheExtension() throws {
        var entry = Rule(id: "telemetry", action: .deny, destination: Destination(.domain, "telemetry.example"))
        entry.groupID = "list"
        var list = RuleGroup(id: "list", isBlocklist: true, name: "Telemetry")
        list.disabledInProfiles = ["work"]
        let configuration = Configuration(policy: Policy(rules: [entry], groups: [list]), profiles: [Profile(id: "work", name: "Work")])
        let plain = try LSBackup.export(configuration, options: LSBackupExportOptions(exportDate: now))
        XCTAssertTrue(plain.report.findings(of: .lossy).contains { $0.key == "disabledInProfiles" }, "\(plain.report.findings)")
        XCTAssertFalse(String(decoding: plain.data, as: UTF8.self).contains("groupsDisabledInProfiles"))
        let hand = """
            {"bundleVersion": 8015, "groups": {"g": {"userProvidedName": "G", "isActive": true}}, "profiles": {"p": {"name": "P"}},
             "x-openconnection": {"format": 1, "groupsDisabledInProfiles": {"g": ["p", "gone"], "nope": ["p"]}}}
            """
        let imported = try LSBackup.import(data(hand), options: LSBackupImportOptions(now: now))
        XCTAssertEqual(imported.configuration.policy.groups?.first?.disabledInProfiles, ["p"])
        XCTAssertEqual(imported.report.findings(of: .lossy).filter { $0.path.contains("groupsDisabledInProfiles") }.count, 2)
    }
}
