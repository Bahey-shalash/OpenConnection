import XCTest
import PolicyCore
@testable import OpenConnectionKit

/// BUG-ACT-01, BUG-ACT-02, BUG-MDL-11: the background work starts at launch from the model, not from a window or the menu bar
/// label, so it runs with the main window closed and the menu bar item hidden. No test here builds a view.
@MainActor final class LaunchStartsBackgroundWorkTests: XCTestCase {
    private final class Registrar: HotKeyRegistering {
        var registered: [HotKeyAction: HotKeyCombo] = [:]
        var onTrigger: ((HotKeyAction) -> Void)?
        func register(_ action: HotKeyAction, combo: HotKeyCombo) -> Bool {
            registered[action] = combo
            return true
        }
        func unregister(_ action: HotKeyAction) { registered.removeValue(forKey: action) }
    }
    private let cmdOpt = UInt32(0x100 | 0x800)  // cmdKey | optionKey

    private func makeModel(_ registrar: Registrar = Registrar()) -> AppModel {
        AppModel(notifier: RecordingNotifier(), hotKeyRegistrar: registrar)
    }
    /// Waits for main-actor work the model scheduled (observation callbacks, the one-second ticker).
    private func waitUntil(timeout: TimeInterval = 3, _ condition: () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while !condition() && Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
    }

    func testStartRunsTheTickerSoAlertCountdownsAdvanceWithNoWindowOpen() async {
        let model = makeModel()
        model.store.settings.alert.timeoutEnabled = true
        model.store.settings.alert.timeoutSeconds = 30
        model.alerts.enqueue(sampleRequest())
        XCTAssertEqual(model.alerts.remainingSeconds, 30)
        XCTAssertFalse(model.backgroundTasksRunning, "nothing runs before launch")
        model.start()
        XCTAssertTrue(model.backgroundTasksRunning)
        await waitUntil { (model.alerts.remainingSeconds ?? 30) < 30 }
        XCTAssertLessThan(model.alerts.remainingSeconds ?? 30, 30, "the ticker counts the alert down without any view")
    }

    func testStartRegistersSavedShortcutsWithNoWindowOrMenuBarItem() {
        let registrar = Registrar()
        let model = makeModel(registrar)
        model.store.settings.hotKeys.monitor = HotKeyCombo(keyCode: 46, modifiers: cmdOpt)
        model.start()
        XCTAssertEqual(registrar.registered[.monitor]?.keyCode, 46)
        var opened: [String] = []
        model.attachWindows(open: { opened.append($0) }, dismiss: { _ in })
        registrar.onTrigger?(.monitor)
        XCTAssertEqual(opened, ["monitor"], "a shortcut opens its window once the scenes attached the window actions")
    }

    func testStartingTwiceStartsOnce() {
        let registrar = Registrar()
        let model = makeModel(registrar)
        XCTAssertTrue(model.start())
        model.store.settings.hotKeys.monitor = HotKeyCombo(keyCode: 46, modifiers: cmdOpt)
        XCTAssertFalse(model.start(), "a second start does nothing")
        XCTAssertNil(registrar.registered[.monitor], "the second start did not re-apply shortcuts")
        XCTAssertTrue(model.backgroundTasksRunning)
    }

    func testAlertWindowOpensAndClosesAsAlertsComeAndGoWithoutTheMenuBarLabel() async {
        let model = makeModel()
        var opened: [String] = []
        var dismissed: [String] = []
        model.attachWindows(open: { opened.append($0) }, dismiss: { dismissed.append($0) })
        XCTAssertEqual(opened, [], "no alert, no window")
        let general = GeneralAlert(title: "Subscription", message: "Updated")
        model.alerts.postGeneral(general)
        await waitUntil { !opened.isEmpty }
        XCTAssertEqual(opened, ["alert"])
        model.alerts.enqueue(sampleRequest())
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(opened, ["alert"], "a second alert behind the first does not reopen the window")
        model.alerts.dismissGeneral(general.id)
        model.alerts.dismissCurrent()
        await waitUntil { !dismissed.isEmpty }
        XCTAssertEqual(dismissed, ["alert"], "the window closes when no alert is left")
    }

    func testAnAlertAlreadyWaitingOpensItsWindowWhenTheWindowActionsAttach() {
        let model = makeModel()
        var opened: [String] = []
        model.alerts.enqueue(sampleRequest())
        model.attachWindows(open: { opened.append($0) }, dismiss: { _ in })
        XCTAssertEqual(opened, ["alert"])
        model.attachWindows(open: { opened.append($0) }, dismiss: { _ in })
        XCTAssertEqual(opened, ["alert"], "a window attaching again does not reopen the alert window")
    }
}
