import Foundation
@testable import PolicyCore

/// One valid `Configuration` in which every stored property of the rule model is set at least once, plus one rule with
/// nothing optional set. The goldens of the configuration store, the `Policy` JSON, the rule IDs and the `.lsbackup` export
/// are all made from it, so a change to the model shows up in every format at once.
enum GoldenConfiguration {
    /// Whole seconds: the ISO 8601 encoder writes no fractions.
    static let deadline = Date(timeIntervalSince1970: 1_900_000_000)
    static let exportDate = Date(timeIntervalSince1970: 1_790_000_000)

    static func make() -> Configuration {
        var full = Rule(id: "r-full", action: .allow, priority: 1, destination: Destination(.domain))
        full.destination?.values = ["example.com", "example.org"]
        full.enabled = true
        full.groupID = "mine"
        full.profileID = "home"
        full.process = IdentityPattern(path: "/Applications/Example.app/Contents/MacOS/Example", requireTrustedSignature: true)
        full.process?.identifyingProperty = "/Applications/Example.app/Contents/MacOS/Example"
        full.helper = IdentityPattern(codeIdentifier: "org.example.helper", teamIdentifier: "ABCDE12345")
        full.userID = 501
        full.direction = .outgoing
        full.transport = .tcp
        full.protocolNumber = 6
        full.notes = "Web / API, caf\u{E9}"
        full.requiresLocalIdentityBaseline = true
        full.ports = [PortRange(443), PortRange(8000, 8100)]
        full.lifetime = Lifetime(.untilDate, deadline: deadline)
        full.hideFromMonitor = true
        full.notify = false
        full.playSound = true
        full.isApproved = false

        var notify = Rule(id: "r-notify", action: .allow, destination: Destination(.host, "a.example"))
        notify.presentation = .notify
        notify.notificationCondition = .deniedOnly
        var sound = Rule(id: "r-sound", action: .allow, destination: Destination(.multicast))
        sound.presentation = .playSound
        sound.notificationCondition = .allowedOnly
        var hide = Rule(id: "r-hide", action: .allow, destination: Destination(.bonjour))
        hide.presentation = .hideFromMonitor
        var bpf = Rule(id: "r-bpf", action: .deny)
        bpf.bpfTarget = true

        var process = Rule(id: "r-quit", action: .deny, destination: Destination(.ip, "192.0.2.1"))
        process.lifetime = Lifetime(.untilProcessExit, token: "audit-token:" + Data(repeating: 7, count: 32).base64EncodedString())
        process.direction = .incoming
        process.transport = .other
        process.protocolNumber = 47
        var boot = Rule(id: "r-boot", action: .ask, priority: -1, destination: Destination(.cidr, "10.0.0.0/8"))
        boot.lifetime = Lifetime(.untilRestart, token: "boot:1790000000.250000")
        boot.transport = .udp
        var logout = Rule(id: "r-logout", action: .deny, destination: Destination(.localNetwork))
        logout.lifetime = Lifetime(.untilLogout, token: "audit-session:100001")
        logout.transport = .icmp
        var login = Rule(id: "r-login", action: .allow, destination: Destination(.broadcast))
        login.lifetime = Lifetime(.untilLogin, token: "audit-session:100001")
        var once = Rule(id: "r-once", action: .allow, destination: Destination(.ip))
        once.destination?.values = ["192.0.2.10-192.0.2.20", "2001:db8::1"]
        once.lifetime = Lifetime(.once)
        var forever = Rule(id: "r-forever", action: .deny, destination: Destination(.any))
        forever.lifetime = Lifetime(.forever)
        forever.process = IdentityPattern(codeIdentifier: "org.example.tool", teamIdentifier: "ABCDE12345")
        forever.process?.identifyingProperty = "identifier.ABCDE12345/org.example.tool"

        var listed = Rule(id: "bl-ads", action: .deny, destination: Destination(.domain, "ads.example"))
        listed.groupID = "ads"
        var listedHost = Rule(id: "bl-host", action: .deny, destination: Destination(.host, "metrics.example"))
        listedHost.groupID = "ads"
        var listedRange = Rule(id: "bl-range", action: .deny, destination: Destination(.cidr, "198.51.100.0/24"))
        listedRange.groupID = "ads"

        let minimal = Rule(id: "r-min", action: .deny)

        var mine = RuleGroup(id: "mine", name: "Mine", descriptionText: "Hand made")
        mine.disabledInProfiles = ["work"]
        let ads = RuleGroup(
            id: "ads", enabled: false, isBlocklist: true, name: "Ads", descriptionText: "Tracking list", disabledDomains: ["off.example"],
            disabledHosts: ["off-host.example"], disabledIPRanges: ["203.0.113.0/24"])
        let policy = Policy(
            rules: [full, notify, sound, hide, bpf, process, boot, logout, login, once, forever, listed, listedHost, listedRange, minimal],
            groups: [mine, ads, RuleGroup(id: "empty")], mode: .silentDeny, filterEnabled: true, localNetworkAddresses: ["100.64.0.0/10"],
            broadcastAddresses: ["192.168.1.255"])
        let home = Profile(
            id: "home", name: "Home", mode: .silentAllow, priority: 4,
            networks: [
                NetworkMatch(interfaceName: "en0", networkFingerprint: "fp-1", wifiSSID: "HomeNet", vpnRemoteHostname: "vpn.example"),
                NetworkMatch(wifiSSID: "HomeNet-5G")
            ])
        return Configuration(policy: policy, profiles: [home, Profile(id: "work", name: "Work")])
    }
}
