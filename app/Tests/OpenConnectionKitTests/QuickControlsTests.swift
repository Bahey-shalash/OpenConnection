@testable import OpenConnectionKit
import PolicyCore
import Foundation
import Testing

/// The quick controls of the toolbar, the menu and the Control Center: one state shared with the settings.
@MainActor struct QuickControlsTests {
    /// Pins invariants.md U21: the banner follows `blockAllTraffic`, which the toolbar, the menu and the setting share.
    @Test("Block All Traffic is one setting shared by the toolbar, the menu and the settings")
    func blockAllTrafficIsOneSettingSharedByTheToolbarAndTheMenu() {
        let model = AppGraph.testing(notifier: RecordingNotifier())
        #expect(!model.controls.blockAllTraffic)
        #expect(!model.store.settings.general.blockAllTraffic)
        model.controls.blockAllTraffic = true
        #expect(model.store.settings.general.blockAllTraffic)
        model.store.settings.general.blockAllTraffic = false
        #expect(!model.controls.blockAllTraffic, "the setting and the switch are one state")
    }

    @Test("a filter that keeps blocking without its service says so and can be switched off")
    func aFilterThatKeepsBlockingCanBeSwitchedOff() async {
        let model = AppGraph.testing()
        var runs = true
        model.controls.filterRuns = { runs }
        model.controls.switchFilterOff = { runs = false }
        #expect(model.controls.protection == .noService)
        #expect(!model.controls.isHeldClosed, "nothing was blocked")
        model.controls.operationMode = .silentDeny
        #expect(model.controls.isHeldClosed)
        #expect(model.controls.protectionDetail != ProtectionState.noService.detail)
        #expect(model.home.headline == "Every new connection is blocked")
        model.controls.filterEnabled = false
        #expect(!model.controls.isHeldClosed, "a protection that is off keeps nothing blocked")
        model.controls.blockAllTraffic = true
        model.controls.filterEnabled = true
        #expect(model.controls.isHeldClosed)
        await model.controls.letEverythingThrough()
        #expect(!model.controls.isHeldClosed)
        #expect(model.home.headline == "Your Mac is not protected")
    }

    @Test("the tiles drive the same state as the settings")
    func tilesDriveTheSameStateAsTheSettings() throws {
        let model = AppGraph.testing()
        let c = ProfileController(store: model.store)
        let p = try c.create(name: "Home", mode: .silentAllow)
        model.controls.activateProfile(p.id)
        #expect(model.controls.activeProfileName == "Home")
        #expect(model.controls.operationMode == .silentAllow)
        model.controls.operationMode = .silentDeny
        #expect(model.store.mode == .silentDeny)
        model.controls.filterEnabled = false
        #expect(!model.store.settings.general.filterEnabled)
        model.store.settings.security.allowProfileSwitching = false
        model.controls.activateProfile(nil)
        #expect(model.controls.notice != nil, "a locked profile switch is reported, not ignored")
        #expect(model.store.activeProfileID == p.id)
    }
}
