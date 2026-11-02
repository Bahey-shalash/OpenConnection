import Foundation
import Testing
@testable import OpenConnectionKit

/// What the app's lifecycle wires up for the rest of the app.
@MainActor struct AppLifecycleTests {
    @Test("a triggered shortcut reaches the handler and opens its window")
    func triggeredShortcutReachesTheHandlerAndOpensItsWindow() {
        let reg = FakeHotKeyRegistrar()
        let model = AppGraph.testing(hotKeyRegistrar: reg)
        var opened: [String] = []
        model.navigator.windowOpener = { opened.append($0) }
        model.store.settings.hotKeys.monitor = HotKeyCombo(keyCode: 46, modifiers: HotKeyFakes.commandOption)
        model.lifecycle.applyHotKeys()
        reg.onTrigger?(.monitor)
        reg.onTrigger?(.controlCenter)
        #expect(opened == ["monitor", "controlcenter"])
        #expect(reg.registered[.monitor]?.keyCode == 46)
    }
}
