import Foundation
import PolicyCore
@testable import OpenConnectionKit

/// One fully specified app state with fixed dates, used by the golden file tests.
enum FixedAppState {
    static let created = Date(timeIntervalSince1970: 1_800_000_000)
    static let modified = Date(timeIntervalSince1970: 1_800_000_600)
    static let used = Date(timeIntervalSince1970: 1_800_001_200)

    static func settings() -> AppSettings {
        var s = AppSettings()
        s.profiles.rememberedNetworks.remember(.deactivate, on: NetworkMatch(networkFingerprint: "gw:192.0.2.1", wifiSSID: "Airport"))
        s.general.filterEnabled = false
        s.general.welcomeShown = true
        s.alert.timeoutEnabled = true
        s.alert.timeoutSeconds = 45
        s.alert.timeoutAction = .allow
        s.alert.defaultLifetime = .forever
        s.alert.defaultScope = .domain
        s.monitor.range = .day
        s.monitor.myLocation = AppSettings.ManualLocation(latitude: 46.52, longitude: 6.63, name: "Lausanne")
        s.security.allowProfileSwitching = false
        s.advanced.markNewRulesUnapproved = true
        s.notifications.soundName = "Glass"
        s.update.lastChecked = Date(timeIntervalSince1970: 1_800_002_000)
        s.update.lastResult = "Up to date"
        s.dns.enabled = true
        s.hotKeys.monitor = HotKeyCombo(keyCode: 46, modifiers: 768)
        s.dnsProxy = "{\"enabled\":true}"
        return s
    }

    static func state() -> PersistedState {
        var allow = Rule(id: "RULE-A", action: .allow, destination: Destination(.domain, "example.org"))
        allow.process = IdentityPattern(path: "/usr/bin/curl")
        allow.groupID = "GROUP-LOCAL"
        allow.notes = "kept"
        var deny = Rule(id: "RULE-B", action: .deny, destination: Destination(.domain, "ads.example.net"))
        deny.lifetime = Lifetime(.untilDate, deadline: Date(timeIntervalSince1970: 1_900_000_000))
        deny.profileID = "PROFILE-1"
        let policy = Policy(
            rules: [allow, deny],
            groups: [RuleGroup(id: "GROUP-LOCAL", enabled: true, isBlocklist: false), RuleGroup(id: "GROUP-LIST", enabled: false, isBlocklist: true)],
            mode: .silentDeny)
        var ruleA = RuleMetadata(createdAt: created)
        ruleA.modifiedAt = modified
        ruleA.lastUsedAt = used
        ruleA.useCount = 3
        var ruleB = RuleMetadata(createdAt: created, approved: false)
        ruleB.modifiedAt = created
        var local = GroupMetadata(name: "Mine", details: "Hand made", kind: .local)
        local.disableNewAllowRules = true
        var list = GroupMetadata(name: "Ads", kind: .builtIn, subscriptionURL: "https://lists.example.com/ads.txt")
        list.lastChecked = used
        list.lastChanged = modified
        list.lastError = "timed out"
        list.builtInID = "ads"
        return PersistedState(
            configuration: Configuration(policy: policy, profiles: [Profile(id: "PROFILE-1", name: "Work", mode: .silentAllow, priority: 1)]),
            ruleMetadata: ["RULE-A": ruleA, "RULE-B": ruleB], groupMetadata: ["GROUP-LOCAL": local, "GROUP-LIST": list], activeProfileID: "PROFILE-1",
            settings: settings())
    }
}
