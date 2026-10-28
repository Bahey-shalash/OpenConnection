import XCTest
import PolicyCore
@testable import OpenConnectionKit
@testable import AgentClient

@MainActor final class ProfileControllerTests: XCTestCase {
    func testCreateValidatesNames() throws {
        let c = ProfileController(store: makeStore())
        XCTAssertThrowsError(try c.create(name: " ")) { XCTAssertEqual($0 as? ProfileError, .emptyName) }
        let p = try c.create(name: "Home", mode: .silentAllow)
        XCTAssertThrowsError(try c.create(name: "home")) { XCTAssertEqual($0 as? ProfileError, .duplicateName) }
        try c.rename(p.id, to: "House")
        XCTAssertEqual(c.profiles.first?.name, "House")
    }
    func testActivationSetsModeAndRespectsSecuritySetting() throws {
        let store = makeStore()
        let c = ProfileController(store: store)
        let p = try c.create(name: "Café", mode: .silentDeny)
        try c.activate(p.id)
        XCTAssertEqual(store.activeProfileID, p.id)
        XCTAssertEqual(store.mode, .silentDeny)
        XCTAssertEqual(c.active?.name, "Café")
        store.settings.security.allowProfileSwitching = false
        XCTAssertThrowsError(try c.activate(nil)) { XCTAssertEqual($0 as? ProfileError, .switchingNotAllowed) }
        XCTAssertEqual(store.activeProfileID, p.id)
        store.settings.security.allowProfileSwitching = true
        try c.activate(nil)
        XCTAssertNil(store.activeProfileID)
        XCTAssertThrowsError(try c.activate("missing"))
    }
    func testChangingActiveProfileModeUpdatesOperationMode() throws {
        let store = makeStore()
        let c = ProfileController(store: store)
        let p = try c.create(name: "A")
        try c.activate(p.id)
        try c.setMode(.silentAllow, for: p.id)
        XCTAssertEqual(store.mode, .silentAllow)
    }
    func testAutomaticSwitchingAndUnknownNetworkChoices() throws {
        let store = makeStore()
        let c = ProfileController(store: store)
        let home = try c.create(name: "Home", mode: .silentAllow, networks: [NetworkMatch(wifiSSID: "HomeNet")])
        c.networkChanged(NetworkContext(wifiSSID: "HomeNet"))
        XCTAssertNil(store.activeProfileID, "automatic switching is off by default")
        store.settings.profiles.automaticSwitching = true
        c.networkChanged(NetworkContext(wifiSSID: "HomeNet"))
        XCTAssertEqual(store.activeProfileID, home.id)
        c.networkChanged(NetworkContext(wifiSSID: "Cafe"))
        XCTAssertNotNil(c.networkQuestion)
        store.settings.profiles.unknownNetwork = .deactivate
        c.networkChanged(NetworkContext(wifiSSID: "Cafe"))
        XCTAssertNil(store.activeProfileID)
        XCTAssertNil(c.networkQuestion)
        store.settings.profiles.unknownNetwork = .activate
        store.settings.profiles.unknownNetworkProfileID = home.id
        c.networkChanged(NetworkContext(wifiSSID: "Cafe"))
        XCTAssertEqual(store.activeProfileID, home.id)
        store.settings.profiles.unknownNetwork = .ask
        c.networkChanged(NetworkContext(wifiSSID: "Library"))
        try c.answerNetworkQuestion(profileID: home.id, remember: true)
        XCTAssertEqual(store.profiles.first?.networks.count, 2)
        XCTAssertNil(c.networkQuestion)
    }
}
