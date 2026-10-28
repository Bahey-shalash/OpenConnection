import Foundation

/// Decides whether a keyboard shortcut of the connection alert may fire.
/// A shortcut without a modifier key is a plain letter (or Return/Escape): while a text field of the alert has focus it is typing, not an answer.
enum AlertShortcutPolicy {
    static func isEnabled(hasModifier: Bool, textFieldFocused: Bool) -> Bool {
        hasModifier || !textFieldFocused
    }
}
