import Testing
@testable import OpenConnectionKit

/// Which shortcuts are refused: those without a modifier, the reserved ones and the ones another action already uses.
@MainActor struct HotKeyValidationTests {
    private let commandOption = HotKeyFakes.commandOption

    @Test("a shortcut is refused when it lacks a modifier, is reserved or is already used")
    func shortcutIsRefusedWhenItLacksAModifierIsReservedOrIsAlreadyUsed() throws {
        let keyboard = try HotKeyFakes.keyboard()
        #expect(
            HotKeyValidation.check(HotKeyCombo(keyCode: 46, modifiers: 0x200), action: .monitor, existing: [:], on: keyboard) == .needsModifier,
            "shift alone is not enough")
        #expect(HotKeyValidation.check(HotKeyCombo(keyCode: 12, modifiers: 0x100), action: .monitor, existing: [:], on: keyboard) == .reserved("⌘Q"))
        #expect(HotKeyValidation.check(HotKeyCombo(keyCode: 46, modifiers: commandOption), action: .monitor, existing: [:], on: keyboard) == nil)
        let a = HotKeyCombo(keyCode: 46, modifiers: commandOption)
        #expect(HotKeyValidation.check(a, action: .monitor, existing: [.controlCenter: a], on: keyboard) == .duplicate(.controlCenter))
    }

    @Test("the shortcuts of macOS are known by their letter, wherever the keyboard has it")
    func theShortcutsOfMacOSAreKnownByTheirLetter() throws {
        let french = try HotKeyFakes.keyboard("French")
        func check(_ key: UInt32, _ modifiers: UInt32 = 0x100) -> HotKeyValidation? {
            HotKeyValidation.check(HotKeyCombo(keyCode: key, modifiers: modifiers), action: .monitor, existing: [:], on: french)
        }
        #expect(check(0) == .reserved("⌘Q") && check(6) == .reserved("⌘W") && check(41) == .reserved("⌘M"))
        #expect(check(49) == .reserved("⌘Space") && check(48) == .reserved("⌘Tab"))
        #expect(check(12) == nil && check(13) == nil, "these write A and Z there")
        #expect(check(0, commandOption) == nil)
    }

    @Test("a shortcut that quits apps on the new keyboard is given back, and works again on the old one")
    func aShortcutThatQuitsAppsOnTheNewKeyboardIsGivenBack() throws {
        let registrar = FakeHotKeyRegistrar()
        let keyboard = try HotKeyFakes.keyboard()
        let hotKeys = HotKeyCoordinator(registrar: registrar, keyboard: keyboard)
        var settings = AppSettings.HotKeys()
        settings.monitor = HotKeyCombo(keyCode: 0, modifiers: 0x100)
        hotKeys.apply(settings)
        #expect(registrar.registered[.monitor] != nil)
        keyboard.use(try HotKeyFakes.layout("French"))
        #expect(registrar.registered[.monitor] == nil && hotKeys.errors[.monitor] == .reserved("⌘Q"))
        keyboard.use(try HotKeyFakes.layout("US"))
        #expect(registrar.registered[.monitor] != nil && hotKeys.errors.isEmpty)
    }

    /// That keyboard writes Dvorak, and QWERTY while Command is held, which is what a shortcut with Command does.
    @Test("a keyboard that changes its letters with Command is read with Command held")
    func aKeyboardThatChangesWithCommand() throws {
        let keyboard = try HotKeyFakes.keyboard("DVORAK-QWERTYCMD")
        func check(_ key: UInt32) -> HotKeyValidation? {
            HotKeyValidation.check(HotKeyCombo(keyCode: key, modifiers: 0x100), action: .monitor, existing: [:], on: keyboard)
        }
        #expect(check(12) == .reserved("⌘Q") && check(13) == .reserved("⌘W"))
        #expect(check(7) == nil, "this writes Q only without Command")
        #expect(HotKeyCombo(keyCode: 12, modifiers: 0x100).display(on: keyboard) == "⌘Q")
        #expect(HotKeyCombo(keyCode: 12, modifiers: HotKeyFakes.commandOption).display(on: keyboard) == "⌥⌘Q")
        #expect(HotKeyCombo(keyCode: 12, modifiers: 0x1000).display(on: keyboard) == "⌃'")
    }
}
