import Testing
@testable import OpenConnectionKit

/// How a shortcut is written for the user.
@MainActor struct HotKeyComboTests {
    @Test("a combination is shown with its modifiers and key name")
    func combinationIsShownWithItsModifiersAndKeyName() throws {
        let keyboard = try HotKeyFakes.keyboard()
        #expect(HotKeyCombo(keyCode: 46, modifiers: UInt32(0x1000 | 0x800 | 0x100)).display(on: keyboard) == "⌃⌥⌘M")
        #expect(HotKeyCombo(keyCode: 49, modifiers: 0x200).keyName(on: keyboard) == "Space")
    }

    @Test(
        "a key is called what stands on it",
        arguments: [("US", "ZY;[-"), ("German", "YZÖÜß"), ("French", "WYM^)"), ("SwissGerman", "YZÖÜ'")])
    func aKeyIsCalledWhatStandsOnIt(layout: String, names: String) throws {
        let keyboard = try HotKeyFakes.keyboard(layout)
        let keys: [UInt32] = [6, 16, 41, 33, 27]
        #expect(keys.map { HotKeyCombo(keyCode: $0, modifiers: 0x100).keyName(on: keyboard) }.joined() == names)
    }

    @Test("keys that write nothing, and those of the number pad, are not taken for others")
    func keysThatWriteNothing() throws {
        for keyboard in [try HotKeyFakes.keyboard("German"), KeyboardLayout(source: nil)] {
            let names = [36, 48, 51, 53, 122, 126, 83].map { HotKeyCombo(keyCode: $0, modifiers: 0x100).keyName(on: keyboard) }
            #expect(names == ["Return", "Tab", "Delete", "Esc", "F1", "↑", "Key 83"])
        }
        #expect(HotKeyCombo(keyCode: 6, modifiers: 0).keyName(on: KeyboardLayout(source: nil)) == "Z", "macOS has no layout to tell")
    }

    @Test("the name follows the keyboard, and the key stays the same")
    func theNameFollowsTheKeyboard() throws {
        let keyboard = try HotKeyFakes.keyboard()
        let combo = HotKeyCombo(keyCode: 6, modifiers: 0x100)
        #expect(combo.display(on: keyboard) == "⌘Z")
        keyboard.use(try HotKeyFakes.layout("German"))
        #expect(combo.display(on: keyboard) == "⌘Y")
    }
}
