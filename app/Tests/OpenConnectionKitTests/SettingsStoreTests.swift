import Foundation
import Testing
@testable import OpenConnectionKit

/// Settings that change as a whole: reset to the start, or read from a backup.
@MainActor struct SettingsStoreTests {
    @Test("restoring the defaults resets the choices and keeps what happened once")
    func restoringTheDefaultsKeepsWhatHappenedOnce() {
        var changed = AppSettings()
        changed.general.welcomeShown = true
        changed.general.builtInBlocklistsInstalled = true
        changed.general.blockAllTraffic = true
        changed.alert.timeoutEnabled = true
        changed.dnsProxy = "{}"
        let store = SettingsStore(changed)
        store.restoreDefaults()
        var expected = AppSettings()
        expected.general.welcomeShown = true
        expected.general.builtInBlocklistsInstalled = true
        expected.dnsProxy = "{}"
        #expect(store.settings == expected, "the welcome tour and lists the person deleted stay away")
    }

    @Test("a shortcut that the settings no longer have stops working, whoever changed them")
    func shortcutTheSettingsNoLongerHaveStopsWorking() {
        let registrar = FakeHotKeyRegistrar()
        let model = AppGraph.testing(hotKeyRegistrar: registrar)
        model.lifecycle.start()
        model.store.settings.hotKeys.monitor = HotKeyCombo(keyCode: 46, modifiers: HotKeyFakes.commandOption)
        #expect(registrar.registered[.monitor]?.keyCode == 46)
        model.store.settingsStore.restoreDefaults()
        #expect(registrar.registered.isEmpty)
    }
}
