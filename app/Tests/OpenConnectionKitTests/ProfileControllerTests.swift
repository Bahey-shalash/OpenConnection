import PolicyCore
import Testing
@testable import OpenConnectionKit

/// Creating, renaming and activating profiles, and the automatic switching by network.
@MainActor struct ProfileControllerTests {
    @Test("creating a profile validates its name")
    func creatingAProfileValidatesItsName() throws {
        let c = ProfileController(store: makeStore())
        #expect(throws: ProfileError.emptyName) { try c.create(name: " ") }
        let p = try c.create(name: "Home", mode: .silentAllow)
        #expect(throws: ProfileError.duplicateName) { try c.create(name: "home") }
        try c.rename(p.id, to: "House")
        #expect(c.profiles.first?.name == "House")
    }

    @Test("activating a profile sets the mode and respects the security setting")
    func activatingAProfileSetsTheModeAndRespectsTheSecuritySetting() throws {
        let store = makeStore()
        let c = ProfileController(store: store)
        let p = try c.create(name: "Café", mode: .silentDeny)
        try c.activate(p.id)
        #expect(store.activeProfileID == p.id)
        #expect(store.mode == .silentDeny)
        #expect(c.active?.name == "Café")
        store.settings.security.allowProfileSwitching = false
        #expect(throws: ProfileError.switchingNotAllowed) { try c.activate(nil) }
        #expect(store.activeProfileID == p.id)
        store.settings.security.allowProfileSwitching = true
        try c.activate(nil)
        #expect(store.activeProfileID == nil)
        #expect(throws: (any Error).self) { try c.activate("missing") }
    }

    @Test("changing the active profile's mode updates the operation mode")
    func changingTheActiveProfilesModeUpdatesTheOperationMode() throws {
        let store = makeStore()
        let c = ProfileController(store: store)
        let p = try c.create(name: "A")
        try c.activate(p.id)
        try c.setMode(.silentAllow, for: p.id)
        #expect(store.mode == .silentAllow)
    }

    @Test("automatic switching follows the network and the unknown network setting")
    func automaticSwitchingFollowsTheNetworkAndTheUnknownNetworkSetting() throws {
        let store = makeStore()
        let c = ProfileController(store: store)
        let home = try c.create(name: "Home", mode: .silentAllow, networks: [NetworkMatch(wifiSSID: "HomeNet")])
        c.networkChanged(NetworkContext(wifiSSID: "HomeNet"))
        #expect(store.activeProfileID == nil, "automatic switching is off by default")
        store.settings.profiles.automaticSwitching = true
        c.networkChanged(NetworkContext(wifiSSID: "HomeNet"))
        #expect(store.activeProfileID == home.id)
        c.networkChanged(NetworkContext(wifiSSID: "Cafe"))
        #expect(c.networkQuestion != nil)
        store.settings.profiles.unknownNetwork = .deactivate
        c.networkChanged(NetworkContext(wifiSSID: "Cafe"))
        #expect(store.activeProfileID == nil)
        #expect(c.networkQuestion == nil)
        store.settings.profiles.unknownNetwork = .activate
        store.settings.profiles.unknownNetworkProfileID = home.id
        c.networkChanged(NetworkContext(wifiSSID: "Cafe"))
        #expect(store.activeProfileID == home.id)
        store.settings.profiles.unknownNetwork = .ask
        c.networkChanged(NetworkContext(wifiSSID: "Library"))
        try c.answerNetworkQuestion(profileID: home.id, remember: true)
        #expect(store.profiles.first?.networks.count == 2)
        #expect(c.networkQuestion == nil)
    }
}
