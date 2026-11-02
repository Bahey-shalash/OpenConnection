import Testing
@testable import OpenConnectionKit

/// How a shortcut is written for the user.
struct HotKeyComboTests {
    @Test("a combination is shown with its modifiers and key name")
    func combinationIsShownWithItsModifiersAndKeyName() {
        #expect(HotKeyCombo(keyCode: 46, modifiers: UInt32(0x1000 | 0x800 | 0x100)).display == "⌃⌥⌘M")
        #expect(HotKeyCombo(keyCode: 49, modifiers: 0x200).keyName == "Space")
    }
}
