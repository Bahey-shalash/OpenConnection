import Foundation
import Testing
@testable import PolicyCore

/// The hand-written backup and the sample configuration the `.lsbackup` suites share. The synthetic backup is written by hand from
/// `private research notes` (not produced by this codec), so reading it checks the reader against the spec rather than itself.
enum LSBackupFixture {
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

    static func data(_ text: String) -> Data { Data(text.utf8) }
    static func object(_ data: Data) throws -> [String: Any] { try #require(JSONSerialization.jsonObject(with: data) as? [String: Any]) }
    /// 2026-09-21; the fixture's far-future expiry stays live.
    static let now = Date(timeIntervalSince1970: 1_790_000_000)

    static func sampleConfiguration() -> Configuration {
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
}
