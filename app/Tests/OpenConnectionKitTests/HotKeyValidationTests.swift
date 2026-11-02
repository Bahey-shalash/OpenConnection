import Testing
@testable import OpenConnectionKit

/// Which shortcuts are refused: those without a modifier, the reserved ones and the ones another action already uses.
struct HotKeyValidationTests {
    private let commandOption = HotKeyFakes.commandOption

    @Test("a shortcut is refused when it lacks a modifier, is reserved or is already used")
    func shortcutIsRefusedWhenItLacksAModifierIsReservedOrIsAlreadyUsed() {
        #expect(
            HotKeyValidation.check(HotKeyCombo(keyCode: 46, modifiers: 0x200), action: .monitor, existing: [:]) == .needsModifier, "shift alone is not enough")
        #expect(HotKeyValidation.check(HotKeyCombo(keyCode: 12, modifiers: 0x100), action: .monitor, existing: [:]) == .reserved("⌘Q"))
        #expect(HotKeyValidation.check(HotKeyCombo(keyCode: 46, modifiers: commandOption), action: .monitor, existing: [:]) == nil)
        let a = HotKeyCombo(keyCode: 46, modifiers: commandOption)
        #expect(HotKeyValidation.check(a, action: .monitor, existing: [.controlCenter: a]) == .duplicate(.controlCenter))
    }
}
