import Foundation
import Testing
@testable import PolicyCore

struct ConfigurationTests {
    @Test("a profile is picked by network and a missing or malformed profile is refused")
    func profileIsPickedByNetworkAndAMissingOrMalformedProfileIsRefused() throws {
        let work = Profile(id: "work", name: "Work", mode: .silentDeny, networks: [NetworkMatch(wifiSSID: "Office")])
        let vpn = Profile(id: "vpn", name: "VPN", priority: 1, networks: [NetworkMatch(vpnRemoteHostname: "vpn.example")])
        let configuration = Configuration(policy: Policy(rules: []), profiles: [work, vpn])
        try configuration.validate()
        #expect(configuration.automaticProfile(for: NetworkContext(wifiSSID: "Office"))?.id == "work")
        #expect(configuration.automaticProfile(for: NetworkContext(wifiSSID: "Office", vpnRemoteHostname: "VPN.EXAMPLE"))?.id == "vpn")
        #expect(configuration.automaticProfile(for: NetworkContext(wifiSSID: "Elsewhere")) == nil)
        #expect(try configuration.policy(forProfile: "work").mode == .silentDeny)
        #expect(throws: (any Error).self) { try configuration.policy(forProfile: "missing") }
        var rule = Rule(id: "profile-rule", action: .deny)
        rule.profileID = "missing"
        #expect(throws: (any Error).self) { try Configuration(policy: Policy(rules: [rule]), profiles: [work]).validate() }
        #expect(throws: (any Error).self) {
            try Configuration(policy: Policy(rules: []), profiles: [Profile(id: "x", name: "X", networks: [NetworkMatch()])]).validate()
        }
    }

    @Test("scoping to a profile keeps the unscoped rules and that profile's own")
    func scopingToAProfileKeepsTheUnscopedRulesAndThatProfilesOwn() {
        var work = Rule(id: "work", action: .allow)
        work.profileID = "work"
        var home = Rule(id: "home", action: .deny)
        home.profileID = "home"
        let policy = Policy(rules: [Rule(id: "everywhere", action: .deny), work, home])
        let scoped = policy.scoped(toProfile: "work")
        #expect(scoped.rules.map(\.id) == ["everywhere", "work"])
        #expect(scoped.rules.allSatisfy { $0.profileID == nil })
        #expect(policy.scoped(toProfile: nil).rules.map(\.id) == ["everywhere"])
    }
}
