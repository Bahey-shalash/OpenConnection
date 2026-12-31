import Foundation
import Testing
@testable import PolicyCore

/// `LSBackup`: round trips through the codec, format sniffing and size.
struct LSBackupTests {
    private func data(_ text: String) -> Data { LSBackupFixture.data(text) }
    private func object(_ data: Data) throws -> [String: Any] { try LSBackupFixture.object(data) }
    private func sampleConfiguration() -> Configuration { LSBackupFixture.sampleConfiguration() }
    private let now = LSBackupFixture.now

    @Test("a round trip with the extension keys is lossless")
    func aRoundTripWithTheExtensionKeysIsLossless() throws {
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
        #expect(!exported.report.hasLoss, "\(exported.report.lossFindings)")
        let imported = try LSBackup.import(exported.data, options: LSBackupImportOptions(now: Date(timeIntervalSince1970: 1_790_000_000)))
        // The legacy hide/sound flags come back as two separate presentation rules; every other rule is identical.
        let encode: (Rule) throws -> String = { rule in
            let e = JSONEncoder()
            e.outputFormatting = [.sortedKeys]
            e.dateEncodingStrategy = .iso8601
            return String(decoding: try e.encode(rule), as: UTF8.self)
        }
        let got = Dictionary(uniqueKeysWithValues: try imported.configuration.policy.rules.map { ($0.id, try encode($0)) })
        for rule in config.policy.rules where rule.id != "r-legacy" { #expect(try got[rule.id] == encode(rule), "rule \(rule.id)") }
        #expect(imported.configuration.policy.rules.count == config.policy.rules.count + 2)
        #expect(imported.configuration.policy.rules.filter { $0.presentation == .hideFromMonitor || $0.presentation == .playSound }.count == 2)
        #expect(imported.configuration.policy.mode == .silentDeny)
        #expect(imported.configuration.policy.filterEnabled == false)
        #expect(imported.configuration.policy.localNetworkAddresses == ["100.64.0.0/10"])
        #expect(imported.configuration.policy.broadcastAddresses == ["192.0.2.255"])
        #expect(imported.configuration.profiles.map(\.id) == ["home"])
        #expect(imported.configuration.profiles[0].mode == .silentAllow)
        #expect(imported.configuration.profiles[0].priority == 4)
        #expect(imported.configuration.profiles[0].networks.count == 2)
        let groups = Dictionary(uniqueKeysWithValues: (imported.configuration.policy.groups ?? []).map { ($0.id, $0) })
        #expect(groups["ads"]?.isBlocklist == true)
        #expect(groups["ads"]?.disabledDomains == ["off.example"])
        #expect(groups["mine"]?.descriptionText == "Mine, mine")
    }

    @Test("a round trip without the extension keys keeps the rules and reports the rest")
    func aRoundTripWithoutTheExtensionKeysKeepsTheRulesAndReportsTheRest() throws {
        let config = sampleConfiguration()
        let exported = try LSBackup.export(config, options: LSBackupExportOptions(exportDate: Date(timeIntervalSince1970: 1_790_000_000)))
        func has(_ key: String) -> Bool { exported.report.findings.contains { $0.kind == .lossy && $0.key == key } }
        #expect(has("mode"), "operation mode has no key")
        #expect(has("priority"))
        #expect(has("localNetworkAddresses"))
        let imported = try LSBackup.import(exported.data, options: LSBackupImportOptions(now: Date(timeIntervalSince1970: 1_790_000_000)))
        #expect(imported.configuration.policy.rules.count == config.policy.rules.count + 2)
        #expect(imported.configuration.policy.mode == .interactive)
        #expect(imported.configuration.profiles[0].mode == .interactive)
        // Rules are the same up to ID.
        let web = try #require(imported.configuration.policy.rules.first { $0.destination?.value == "example.com" })
        #expect(web.ports?.count == 2)
        #expect(web.notes == "Web / API")
        #expect(web.lifetime?.deadline == Date(timeIntervalSince1970: 1_900_000_000))
        let cidr = try #require(imported.configuration.policy.rules.first { $0.userID == 501 })
        #expect(cidr.destination?.kind == .ip)
        #expect(cidr.destination?.allValues == ["10.0.0.0-10.255.255.255"])
        #expect(cidr.profileID == "home")
        #expect(imported.configuration.policy.rules.allSatisfy { $0.id.hasPrefix("lsbackup-") })
        // Importing the same bytes twice gives the same IDs.
        #expect(
            try imported.configuration.policy.rules.map(\.id)
                == LSBackup.import(exported.data, options: LSBackupImportOptions(now: Date(timeIntervalSince1970: 1_790_000_000))).configuration.policy.rules
                .map(
                    \.id))
    }

    // MARK: Export omissions

    @Test("format sniffing follows the daemon loader")
    func formatSniffingFollowsTheDaemonLoader() {
        #expect(LSBackup.sniff(data("{}")) == .json)
        #expect(LSBackup.sniff(data("ODREPLOG.0000000" + "xxxxxxxxxx")) == .replicatedLog)
        #expect(LSBackup.sniff(data("ODREPLOG.0000000")) == .unknown, "the loader needs more than 21 bytes")
        #expect(LSBackup.sniff(data("LTSN....")) == .legacy)
        #expect(LSBackup.sniff(data("0123456789abcdefbplist00")) == .legacy)
        #expect(LSBackup.sniff(data("<?xml version=\"1.0\"?>")) == .unknown)
        #expect(LSBackup.sniff(Data()) == .unknown)
        #expect(throws: (any Error).self, "duplicate keys are refused") { try LSBackup.decode(data("{\"rules\": [], \"rules\": []}")) }
    }

    @Test(
        "a file that is not a JSON backup is refused naming its format",
        arguments: [
            ("ODREPLOG.0000000xxxxxxxxxxxxx", "own configuration file"), ("LTSN....", "legacy"), ("<xml/>", "Unknown file format"),
            ("[1,2]", "Unknown file format"),
            ("{\"a\": 1}", "none of the keys"), ("{\"rules\": [}", "not valid JSON")
        ])
    func fileThatIsNotAJSONBackupIsRefusedNamingItsFormat(input: String, word: String) {
        let error = #expect(throws: (any Error).self) { try LSBackup.decode(data(input)) }
        #expect("\(String(describing: error))".contains(word), "\(input)")
    }

    // MARK: Tolerant decoding

    @Test("a large blocklist round trips")
    func aLargeBlocklistRoundTrips() throws {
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
        #expect(imported.configuration.policy.rules.count == entries)
        #expect(imported.configuration.policy.groups?.first?.isBlocklist == true)
        #expect(Date().timeIntervalSince(start) < 60)
    }

    // MARK: Characterization (wave 2)

    /// Pins invariants.md K14: a group switched off for a profile is still off there after a lossless
    /// export and restore.
    @Test("a group switched off for a profile survives a lossless round trip")
    func aGroupSwitchedOffForAProfileSurvivesALosslessRoundTrip() throws {
        var entry = Rule(id: "telemetry", action: .deny, destination: Destination(.domain, "telemetry.example"))
        entry.groupID = "list"
        var list = RuleGroup(id: "list", isBlocklist: true, name: "Telemetry")
        list.disabledInProfiles = ["work"]
        let configuration = Configuration(policy: Policy(rules: [entry], groups: [list]), profiles: [Profile(id: "work", name: "Work")])
        let exported = try LSBackup.export(configuration, options: LSBackupExportOptions(exportDate: now, includeCloneExtensions: true))
        let restored = try LSBackup.import(exported.data, options: LSBackupImportOptions(now: now))
        #expect(restored.configuration.policy.rules.map(\.id) == ["telemetry"])
        #expect(restored.configuration.policy.groups?.first?.disabledInProfiles == ["work"])
        #expect(exported.report.findings(of: .lossy).isEmpty, "\(exported.report.findings)")
        let effective = try restored.configuration.policy(forProfile: "work")
        #expect(effective.groups?.first?.enabled == false, "the list is still off in Work")
    }
}
