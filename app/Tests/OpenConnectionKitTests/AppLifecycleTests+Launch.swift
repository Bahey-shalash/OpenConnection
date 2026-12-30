import Foundation
import PolicyCore
import PortsTestSupport
import Testing
@testable import OpenConnectionKit

/// BUG-ACT-01, BUG-ACT-02, BUG-MDL-11: the background work starts at launch from the model, not from a window or the menu bar
/// label, so it runs with the main window closed and the menu bar item hidden. No test here builds a view.
extension AppLifecycleTests {
    private func makeModel(_ registrar: FakeHotKeyRegistrar = FakeHotKeyRegistrar(), clock: ManualClock = ManualClock()) -> AppGraph {
        AppGraph.testing(notifier: RecordingNotifier(), hotKeyRegistrar: registrar, clock: clock)
    }

    @Test("start runs the ticker so alert countdowns advance with no window open")
    func startRunsTheTickerSoAlertCountdownsAdvanceWithNoWindowOpen() async {
        let clock = ManualClock()
        let model = makeModel(clock: clock)
        model.store.settings.alert.timeoutEnabled = true
        model.store.settings.alert.timeoutSeconds = 20
        model.alerts.enqueue(sampleRequest())
        #expect(model.alerts.countdown.remainingSeconds == 20)
        #expect(!model.lifecycle.backgroundTasksRunning, "nothing runs before launch")
        model.lifecycle.start()
        #expect(model.lifecycle.backgroundTasksRunning)
        await clock.waitForSleepers()
        clock.advance(by: 1)
        await until("the ticker counts the alert down") { (model.alerts.countdown.remainingSeconds ?? 20) < 20 }
        #expect((model.alerts.countdown.remainingSeconds ?? 20) < 20, "the ticker counts the alert down without any view")
    }

    @Test("start registers the saved shortcuts with no window or menu bar item")
    func startRegistersSavedShortcutsWithNoWindowOrMenuBarItem() {
        let registrar = FakeHotKeyRegistrar()
        let model = makeModel(registrar)
        model.store.settings.hotKeys.monitor = HotKeyCombo(keyCode: 46, modifiers: HotKeyFakes.commandOption)
        model.lifecycle.start()
        #expect(registrar.registered[.monitor]?.keyCode == 46)
        var opened: [String] = []
        model.navigator.attachWindows(open: { opened.append($0) }, dismiss: { _ in })
        registrar.onTrigger?(.monitor)
        #expect(opened == ["monitor"], "a shortcut opens its window once the scenes attached the window actions")
    }

    @Test("starting twice starts once")
    func startingTwiceStartsOnce() {
        let registrar = FakeHotKeyRegistrar()
        let model = makeModel(registrar)
        let first = model.lifecycle.start()
        #expect(first)
        model.store.settings.hotKeys.monitor = HotKeyCombo(keyCode: 46, modifiers: HotKeyFakes.commandOption)
        registrar.unregister(.monitor)
        let second = model.lifecycle.start()
        #expect(!second, "a second start does nothing")
        #expect(registrar.registered[.monitor] == nil, "the second start did not re-apply shortcuts")
        #expect(model.lifecycle.backgroundTasksRunning)
    }

    @Test("with no window the destinations are written every five minutes, with one every half minute")
    func destinationsAreWrittenSeldomWithNoWindow() async throws {
        let clock = ManualClock()
        let files = InMemoryFileSystem()
        let url = URL(fileURLWithPath: "/oc-test/destinations.csv")
        let model = AppGraph.testing(destinationLogURL: url, clock: clock, fileSystem: files)
        func connect(_ id: String) {
            model.destinations.merge([
                MonitorConnection(
                    id: id, processPath: "/usr/bin/curl", host: "\(id).example.com", remoteAddress: "203.0.113.4", outcome: .allowed,
                    firstSeen: clock.now(), sent: 1, received: 2)
            ])
        }
        func round() async {
            await clock.waitForSleepers()
            clock.advance(by: 30)
            await clock.waitForSleepers()
        }
        model.rest.windowsChanged(open: false)
        model.lifecycle.start()
        for _ in 0..<4 { await round() }
        connect("quiet")
        await round()
        #expect(!files.exists(url))
        for _ in 0..<8 { await round() }
        #expect(files.exists(url), "five minutes on it is saved")
        model.rest.windowsChanged(open: true)
        connect("shown")
        for _ in 0..<2 { await round() }
        #expect(String(decoding: try files.read(url), as: UTF8.self).contains("shown.example.com"))
    }
}
