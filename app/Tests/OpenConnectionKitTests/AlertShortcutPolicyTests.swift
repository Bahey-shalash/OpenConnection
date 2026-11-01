@testable import OpenConnectionKit
import Foundation
import Testing

/// Which shortcuts of the alert work while a text field has focus.
struct AlertShortcutPolicyTests {
    @Test("a plain letter shortcut does not answer while a text field is focused")
    func plainLetterShortcutsDoNotAnswerWhileATextFieldIsFocused() {
        #expect(!AlertShortcutPolicy.isEnabled(hasModifier: false, textFieldFocused: true))
    }

    @Test("a plain letter shortcut works when no text field is focused")
    func plainLetterShortcutsWorkWhenNoTextFieldIsFocused() {
        #expect(AlertShortcutPolicy.isEnabled(hasModifier: false, textFieldFocused: false))
    }

    @Test("a shortcut with a modifier still works while a text field is focused")
    func modifierShortcutsStillWorkWhileATextFieldIsFocused() {
        #expect(AlertShortcutPolicy.isEnabled(hasModifier: true, textFieldFocused: true))
        #expect(AlertShortcutPolicy.isEnabled(hasModifier: true, textFieldFocused: false))
    }
}
