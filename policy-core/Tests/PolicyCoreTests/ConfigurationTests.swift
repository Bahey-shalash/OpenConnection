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

    /// F-14: many routers have the address 192.168.1.1.
    @Test("a router's address alone matches nothing, and a router that is unknown or another one does not match an entry with one")
    func aRoutersAddressAloneMatchesNothing() throws {
        let address = "gw:192.168.1.1"
        let router = "10:00:00:00:00:01"
        func picked(_ entry: NetworkMatch, _ router: String?, ssid: String? = nil) -> Bool {
            let configuration = Configuration(policy: Policy(rules: []), profiles: [Profile(id: "home", name: "Home", networks: [entry])])
            let network = NetworkContext(interfaceName: "en0", networkFingerprint: address, routerHardwareAddress: router, wifiSSID: ssid)
            return configuration.automaticProfile(for: network) != nil
        }
        let known = NetworkMatch(networkFingerprint: address, routerHardwareAddress: router)
        #expect(picked(known, router))
        #expect(!picked(known, "10:00:00:00:00:02"))
        #expect(!picked(known, nil))
        let old = NetworkMatch(networkFingerprint: address)
        #expect(!picked(old, router) && !picked(old, nil))
        let named = NetworkMatch(networkFingerprint: address, wifiSSID: "Home")
        #expect(picked(named, router, ssid: "Home") && picked(named, nil, ssid: "Home"), "the name tells it from others, as before")
        let both = NetworkMatch(networkFingerprint: address, routerHardwareAddress: router, wifiSSID: "Home")
        #expect(!picked(both, "10:00:00:00:00:02", ssid: "Home") && !picked(both, nil, ssid: "Home"))
        // Only the old entry may mean the network, and only where the answer can be remembered.
        let here = NetworkContext(networkFingerprint: address, routerHardwareAddress: router)
        #expect(old.mayMean(here))
        #expect(!old.mayMean(NetworkContext(networkFingerprint: address)) && !known.mayMean(here) && !named.mayMean(here))
        #expect(!old.mayMean(NetworkContext(networkFingerprint: "gw:10.0.0.1", routerHardwareAddress: router)))
    }

    /// Routers of the group protocols answer with the same hardware address everywhere. An older version stored it, and nothing reports it any more.
    @Test("an entry stored with a hardware address many routers share is read by the rest of it: its Wi-Fi name, or else a question")
    func anEntryWithASharedRouterIsReadByTheRest() throws {
        let address = "gw:10.0.0.1"
        for shared in ["00:00:0c:9f:f0:01", "00:07:b4:00:01:01", "00:00:5e:00:01:01"] {
            let bare = NetworkMatch(networkFingerprint: address, routerHardwareAddress: shared)
            let named = NetworkMatch(networkFingerprint: address, routerHardwareAddress: shared, wifiSSID: "Office")
            let configuration = Configuration(
                policy: Policy(rules: []), profiles: [Profile(id: "bare", name: "B", networks: [bare]), Profile(id: "named", name: "N", networks: [named])])
            func picked(_ router: String?, _ ssid: String? = nil, _ gateway: String = address) -> String? {
                configuration.automaticProfile(for: NetworkContext(networkFingerprint: gateway, routerHardwareAddress: router, wifiSSID: ssid))?.id
            }
            #expect(picked(nil, "Office") == "named", "\(shared)")
            #expect(picked(nil, "Elsewhere") == nil && picked(nil, "Office", "gw:10.0.0.2") == nil)
            // Two companies look the same here, so neither may be taken for the other without a word.
            #expect(picked(nil) == nil && picked("10:00:00:00:00:01") == nil)
            #expect(bare.mayMean(NetworkContext(networkFingerprint: address)))
            #expect(!bare.mayMean(NetworkContext(networkFingerprint: "gw:10.0.0.2")))
            #expect(!bare.mayMean(NetworkContext(networkFingerprint: address, routerHardwareAddress: "10:00:00:00:00:01")), "a router that is told apart")
            #expect(!named.mayMean(NetworkContext(networkFingerprint: address, wifiSSID: "Office")))
            #expect(bare.isWellFormed && bare.knowsOnlyTheRoutersAddress && !named.knowsOnlyTheRoutersAddress)
            #expect(try JSONDecoder().decode(NetworkMatch.self, from: JSONEncoder().encode(bare)) == bare, "kept as it was stored")
        }
    }

    @Test("an entry with a router reads in an older version, and one with a router but no address is refused")
    func anEntryWithARouterReadsInAnOlderVersion() throws {
        let entry = NetworkMatch(networkFingerprint: "gw:192.168.1.1", routerHardwareAddress: "10:00:00:00:00:01")
        let written = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(entry)) as? [String: String])
        #expect(written == ["networkFingerprint": "gw:192.168.1.1", "routerHardwareAddress": "10:00:00:00:00:01"])
        let old = try JSONDecoder().decode(NetworkMatch.self, from: Data(#"{"networkFingerprint":"gw:192.168.1.1"}"#.utf8))
        #expect(old == NetworkMatch(networkFingerprint: "gw:192.168.1.1"))
        #expect(entry.isWellFormed && old.isWellFormed)
        #expect(!NetworkMatch(routerHardwareAddress: "10:00:00:00:00:01").isWellFormed, "an older version would find it empty and refuse everything")
        #expect(!NetworkMatch().isWellFormed && !NetworkMatch(networkFingerprint: "gw:1", wifiSSID: "").isWellFormed)
    }

    /// F-12: only the server was compared, and nothing ever supplied it.
    @Test("a VPN is matched by its name or its server in any case, or as any VPN, and says nothing about the network")
    func aVPNIsMatchedByNameServerOrAsAny() {
        func picked(_ entry: NetworkMatch, _ vpns: [VPNConnection]?, router: String? = nil) -> Bool {
            let configuration = Configuration(policy: Policy(rules: []), profiles: [Profile(id: "p", name: "P", networks: [entry])])
            return configuration.automaticProfile(for: NetworkContext(networkFingerprint: "gw:192.168.1.1", routerHardwareAddress: router, vpns: vpns)) != nil
        }
        let connected = [VPNConnection(name: "Other"), VPNConnection(name: "Büro Zürich", server: "vpn.example.com")]
        #expect(picked(NetworkMatch(vpnRemoteHostname: "BÜRO zürich"), connected))
        #expect(picked(NetworkMatch(vpnRemoteHostname: "VPN.example.com"), connected))
        #expect(!picked(NetworkMatch(vpnRemoteHostname: "example.com"), connected))
        #expect(!picked(NetworkMatch(vpnRemoteHostname: "vpn.example.com"), nil) && !picked(NetworkMatch(vpnRemoteHostname: "vpn.example.com"), []))
        let any = NetworkMatch(vpnRemoteHostname: NetworkMatch.anyVPN)
        #expect(picked(any, [VPNConnection()]) && !picked(any, []) && !picked(any, nil))
        #expect(!picked(NetworkMatch(vpnRemoteHostname: "Office"), [VPNConnection()]))
        let home = NetworkMatch(networkFingerprint: "gw:192.168.1.1", routerHardwareAddress: "10:00:00:00:00:01")
        #expect(!picked(home, connected, router: "10:00:00:00:00:02"), "a VPN does not make another network the known one")
        #expect([VPNConnection(name: "A", server: "b"), VPNConnection(server: "b"), VPNConnection()].map(\.label) == ["A", "b", "*"])
    }

    @Test("a certain VPN goes before any VPN")
    func aCertainVPNGoesBeforeAnyVPN() {
        let any = Profile(id: "a", name: "Any", networks: [NetworkMatch(vpnRemoteHostname: NetworkMatch.anyVPN)])
        let office = Profile(id: "b", name: "Office", networks: [NetworkMatch(vpnRemoteHostname: "Office")])
        let configuration = Configuration(policy: Policy(rules: []), profiles: [any, office])
        #expect(configuration.automaticProfile(for: NetworkContext(vpns: [VPNConnection(name: "Office")]))?.id == "b")
        #expect(configuration.automaticProfile(for: NetworkContext(vpns: [VPNConnection(name: "Other")]))?.id == "a")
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
