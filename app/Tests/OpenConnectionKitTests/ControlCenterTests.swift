import XCTest
import PolicyCore
@testable import OpenConnectionKit

@MainActor final class ControlCenterTests: XCTestCase {
    func testTilesDriveTheSameStateAsSettings() throws {
        let model = AppGraph.testing()
        let c = ProfileController(store: model.store)
        let p = try c.create(name: "Home", mode: .silentAllow)
        model.controls.activateProfile(p.id)
        XCTAssertEqual(model.controls.activeProfileName, "Home")
        XCTAssertEqual(model.controls.operationMode, .silentAllow)
        model.controls.operationMode = .silentDeny
        XCTAssertEqual(model.store.mode, .silentDeny)
        model.controls.filterEnabled = false
        XCTAssertFalse(model.store.settings.general.filterEnabled)
        model.store.settings.security.allowProfileSwitching = false
        model.controls.activateProfile(nil)
        XCTAssertNotNil(model.controls.notice, "a locked profile switch is reported, not ignored")
        XCTAssertEqual(model.store.activeProfileID, p.id)
    }
    func testProfileSwitchNotificationFollowsTheSetting() throws {
        let n = RecordingNotifier()
        let model = AppGraph.testing(notifier: n)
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
        let model = AppGraph.testing()
        model.store.settings.profiles.automaticSwitching = true
        model.profiles.networkChanged(NetworkContext(wifiSSID: "Library"))
        XCTAssertEqual(model.alerts.queue.nextKind, .newNetwork)
        model.profiles.decideLater()
        XCTAssertNil(model.alerts.queue.nextKind)
        XCTAssertThrowsError(try model.profiles.create(name: "  ")) { XCTAssertEqual($0 as? ProfileError, .emptyName) }
        _ = try model.profiles.create(name: "Work")
        XCTAssertThrowsError(try model.profiles.create(name: "work")) { XCTAssertEqual($0 as? ProfileError, .duplicateName) }
    }
}
