import XCTest
import PolicyCore
@testable import OpenConnectionKit

@MainActor final class ControlCenterTests: XCTestCase {
    func testTilesDriveTheSameStateAsSettings() throws {
        let model = AppModel()
        let c = ProfileController(store: model.store)
        let p = try c.create(name: "Home", mode: .silentAllow)
        model.activateProfile(p.id)
        XCTAssertEqual(model.activeProfileName, "Home")
        XCTAssertEqual(model.operationMode, .silentAllow)
        model.operationMode = .silentDeny
        XCTAssertEqual(model.store.mode, .silentDeny)
        model.filterEnabled = false
        XCTAssertFalse(model.store.settings.general.filterEnabled)
        model.store.settings.security.allowProfileSwitching = false
        model.activateProfile(nil)
        XCTAssertNotNil(model.notice, "a locked profile switch is reported, not ignored")
        XCTAssertEqual(model.store.activeProfileID, p.id)
    }
    func testProfileSwitchNotificationFollowsTheSetting() throws {
        let n = RecordingNotifier()
        let model = AppModel(notifier: n)
        let p = try model.profiles.create(name: "Café", networks: [NetworkMatch(wifiSSID: "CafeNet")])
        model.store.settings.profiles.automaticSwitching = true
        model.profiles.networkChanged(NetworkContext(wifiSSID: "CafeNet"))
        XCTAssertEqual(n.posted.first?.kind, .profileSwitch)
        XCTAssertTrue(n.posted.first?.body.contains("Café") == true)
        model.store.settings.notifications.profileSwitching = false
        try model.profiles.activate(nil)
        model.profiles.networkChanged(NetworkContext(wifiSSID: "CafeNet"))
        XCTAssertEqual(n.posted.count, 1)
        _ = p
    }
    func testNewNetworkDecideLaterAndInlineProfileValidation() throws {
        let model = AppModel()
        model.store.settings.profiles.automaticSwitching = true
        model.profiles.networkChanged(NetworkContext(wifiSSID: "Library"))
        XCTAssertEqual(model.alerts.nextKind, .newNetwork)
        model.profiles.decideLater()
        XCTAssertNil(model.alerts.nextKind)
        XCTAssertThrowsError(try model.profiles.create(name: "  ")) { XCTAssertEqual($0 as? ProfileError, .emptyName) }
        _ = try model.profiles.create(name: "Work")
        XCTAssertThrowsError(try model.profiles.create(name: "work")) { XCTAssertEqual($0 as? ProfileError, .duplicateName) }
    }
}
