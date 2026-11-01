import XCTest
@testable import OpenConnectionKit

// MARK: hot keys

@MainActor final class HotKeyTests: XCTestCase {
    final class FakeRegistrar: HotKeyRegistering {
        var registered: [HotKeyAction: HotKeyCombo] = [:]
        var refuse: Set<HotKeyAction> = []
        var onTrigger: ((HotKeyAction) -> Void)?
        func register(_ action: HotKeyAction, combo: HotKeyCombo) -> Bool {
            if refuse.contains(action) { return false }
            registered[action] = combo
            return true
        }
        func unregister(_ action: HotKeyAction) { registered.removeValue(forKey: action) }
    }
    let cmdOpt = UInt32(0x100 | 0x800)  // cmdKey | optionKey
    func testDisplayAndValidation() {
        XCTAssertEqual(HotKeyCombo(keyCode: 46, modifiers: UInt32(0x1000 | 0x800 | 0x100)).display, "⌃⌥⌘M")
        XCTAssertEqual(HotKeyCombo(keyCode: 49, modifiers: 0x200).keyName, "Space")
        XCTAssertEqual(
            HotKeyValidation.check(HotKeyCombo(keyCode: 46, modifiers: 0x200), action: .monitor, existing: [:]), .needsModifier, "shift alone is not enough")
        XCTAssertEqual(HotKeyValidation.check(HotKeyCombo(keyCode: 12, modifiers: 0x100), action: .monitor, existing: [:]), .reserved("⌘Q"))
        XCTAssertNil(HotKeyValidation.check(HotKeyCombo(keyCode: 46, modifiers: cmdOpt), action: .monitor, existing: [:]))
        let a = HotKeyCombo(keyCode: 46, modifiers: cmdOpt)
        XCTAssertEqual(HotKeyValidation.check(a, action: .monitor, existing: [.controlCenter: a]), .duplicate(.controlCenter))
    }
    func testCoordinatorRegistersClearsAndReportsRefusals() {
        let reg = FakeRegistrar()
        let c = HotKeyCoordinator(registrar: reg)
        var keys = AppSettings.HotKeys()
        keys.controlCenter = HotKeyCombo(keyCode: 8, modifiers: cmdOpt)
        keys.monitor = HotKeyCombo(keyCode: 46, modifiers: cmdOpt)
        c.apply(keys)
        XCTAssertEqual(reg.registered.count, 2)
        XCTAssertTrue(c.errors.isEmpty)
        keys.monitor = nil
        c.apply(keys)
        XCTAssertEqual(Set(reg.registered.keys), [.controlCenter])
        reg.refuse = [.controlCenter]
        c.apply(keys)
        XCTAssertEqual(c.errors[.controlCenter], .unavailable)
        keys.controlCenter = HotKeyCombo(keyCode: 8, modifiers: 0)
        c.apply(keys)
        XCTAssertEqual(c.errors[.controlCenter], .needsModifier)
        XCTAssertTrue(reg.registered.isEmpty)
        keys.controlCenter = HotKeyCombo(keyCode: 8, modifiers: cmdOpt)
        keys.monitor = keys.controlCenter
        reg.refuse = []
        c.apply(keys)
        XCTAssertNotNil(c.errors[.monitor] ?? c.errors[.controlCenter], "the same combination cannot serve two actions")
    }
    func testTriggersReachTheHandlerAndOpenWindows() {
        let reg = FakeRegistrar()
        let model = AppGraph.testing(hotKeyRegistrar: reg)
        var opened: [String] = []
        model.navigator.windowOpener = { opened.append($0) }
        model.store.settings.hotKeys.monitor = HotKeyCombo(keyCode: 46, modifiers: cmdOpt)
        model.lifecycle.applyHotKeys()
        reg.onTrigger?(.monitor)
        reg.onTrigger?(.controlCenter)
        XCTAssertEqual(opened, ["monitor", "controlcenter"])
        XCTAssertEqual(reg.registered[.monitor]?.keyCode, 46)
    }
    func testSavedShortcutsRoundTripAndOldFilesLoad() throws {
        var s = AppSettings()
        s.hotKeys.controlCenter = HotKeyCombo(keyCode: 8, modifiers: cmdOpt)
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s)).hotKeys.controlCenter, s.hotKeys.controlCenter)
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(AppSettings())) as! [String: Any]
        json.removeValue(forKey: "hotKeys")
        json["general"] = ["filterEnabled": false]
        var cc = json["controlCenter"] as! [String: Any]
        cc.removeValue(forKey: "widgets")
        json["controlCenter"] = cc
        let old = try JSONDecoder().decode(AppSettings.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(old.hotKeys.controlCenter)
        XCTAssertFalse(old.general.filterEnabled)
        XCTAssertFalse(old.general.welcomeShown)
        XCTAssertEqual(old.controlCenter.widgets, DashboardWidget.defaultArrangement)
    }
}
