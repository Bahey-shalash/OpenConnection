import Testing
@testable import OpenConnectionKit

/// The coordinator registers the saved shortcuts, clears the ones that were removed and reports the ones the system refuses.
@MainActor struct HotKeyCoordinatorTests {
    private let commandOption = HotKeyFakes.commandOption

    @Test("the coordinator registers, clears and reports refusals")
    func coordinatorRegistersClearsAndReportsRefusals() {
        let reg = FakeHotKeyRegistrar()
        let c = HotKeyCoordinator(registrar: reg)
        var keys = AppSettings.HotKeys()
        keys.controlCenter = HotKeyCombo(keyCode: 8, modifiers: commandOption)
        keys.monitor = HotKeyCombo(keyCode: 46, modifiers: commandOption)
        c.apply(keys)
        #expect(reg.registered.count == 2)
        #expect(c.errors.isEmpty)
        keys.monitor = nil
        c.apply(keys)
        #expect(Set(reg.registered.keys) == [.controlCenter])
        reg.refuse = [.controlCenter]
        c.apply(keys)
        #expect(c.errors[.controlCenter] == .unavailable)
        keys.controlCenter = HotKeyCombo(keyCode: 8, modifiers: 0)
        c.apply(keys)
        #expect(c.errors[.controlCenter] == .needsModifier)
        #expect(reg.registered.isEmpty)
        keys.controlCenter = HotKeyCombo(keyCode: 8, modifiers: commandOption)
        keys.monitor = keys.controlCenter
        reg.refuse = []
        c.apply(keys)
        #expect((c.errors[.monitor] ?? c.errors[.controlCenter]) != nil, "the same combination cannot serve two actions")
    }

    @Test("while a shortcut is recorded none of them fires, and afterwards they work again")
    func recordingSilencesTheShortcuts() {
        let reg = FakeHotKeyRegistrar()
        let c = HotKeyCoordinator(registrar: reg)
        var keys = AppSettings.HotKeys()
        keys.controlCenter = HotKeyCombo(keyCode: 8, modifiers: commandOption)
        keys.monitor = HotKeyCombo(keyCode: 46, modifiers: commandOption)
        c.apply(keys)
        c.recording = .monitor
        #expect(reg.registered.isEmpty)
        c.recording = .controlCenter
        #expect(reg.registered.isEmpty, "another row took over")
        keys.monitor = nil
        c.apply(keys)
        #expect(reg.registered.isEmpty, "a change from elsewhere waits for the recording to end")
        c.recording = nil
        #expect(reg.registered == [.controlCenter: HotKeyCombo(keyCode: 8, modifiers: commandOption)])
    }
}
