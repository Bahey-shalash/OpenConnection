import Foundation
import PolicyCore
import SwiftUI

/// Decides whether a keyboard shortcut of the connection alert may fire.
/// A shortcut without a modifier key is a plain letter (or Return/Escape): while a text field of the alert has focus it is typing, not an answer.
enum AlertShortcutPolicy {
    static func isEnabled(hasModifier: Bool, textFieldFocused: Bool) -> Bool {
        hasModifier || !textFieldFocused
    }
}

/// What a key of the connection alert does.
enum AlertShortcutIntent: Equatable {
    /// Allow or deny the connection by key. Ignored for the first second the alert shows (`AlertCoordinator.keyboardConfirm`).
    case answer(Action)
    /// Choose how long the answer lasts.
    case lifetime(LifetimeOption)
    /// Limit the new rule to the active profile, or lift the limit. Does nothing without an active profile.
    case toggleProfile
}

/// A key with the modifier keys it needs.
struct AlertChord: Equatable {
    let key: KeyEquivalent
    let modifiers: EventModifiers
    init(_ key: KeyEquivalent, _ modifiers: EventModifiers = []) {
        self.key = key
        self.modifiers = modifiers
    }
    var keyboardShortcut: KeyboardShortcut { KeyboardShortcut(key, modifiers: modifiers) }
}

/// One keyboard shortcut of the connection alert: what it does and the key that does it. Allow and Deny answer on Return and Escape, or on
/// ⌘-Return and ⌥-Return when the setting "Confirm with Return and Escape" is off; every other row has one key. `AlertShortcut.all` is the
/// one table of them: the alert draws a hidden button for each row and builds the Allow and Deny tooltips from it.
struct AlertShortcut: Equatable {
    let intent: AlertShortcutIntent
    let chord: AlertChord
    /// The key while the setting "Confirm with Return and Escape" is off. Only the answers differ.
    let withoutReturnAndEscape: AlertChord

    init(_ intent: AlertShortcutIntent, _ chord: AlertChord, withoutReturnAndEscape: AlertChord? = nil) {
        self.intent = intent
        self.chord = chord
        self.withoutReturnAndEscape = withoutReturnAndEscape ?? chord
    }

    /// The key to register, for the setting "Confirm with Return and Escape".
    func chord(confirmWithReturnAndEscape: Bool) -> AlertChord { confirmWithReturnAndEscape ? chord : withoutReturnAndEscape }

    /// Whether the key may fire. A key without a modifier is typing while a text field of the alert has focus, and counts only once the person has
    /// turned to the question (`AlertKeyboard`).
    func isEnabled(confirmWithReturnAndEscape: Bool, textFieldFocused: Bool, keysAnswer: Bool) -> Bool {
        let hasModifier = !chord(confirmWithReturnAndEscape: confirmWithReturnAndEscape).modifiers.isEmpty
        return AlertShortcutPolicy.isEnabled(hasModifier: hasModifier, textFieldFocused: textFieldFocused || !keysAnswer)
    }

    /// Every shortcut, in the order of the hidden buttons.
    static let all: [AlertShortcut] = [
        AlertShortcut(.answer(.allow), AlertChord(.return), withoutReturnAndEscape: AlertChord(.return, .command)),
        AlertShortcut(.answer(.deny), AlertChord(.escape), withoutReturnAndEscape: AlertChord(.return, .option)),
        AlertShortcut(.lifetime(.forever), AlertChord("f")),
        AlertShortcut(.lifetime(.once), AlertChord("o")),
        AlertShortcut(.lifetime(.duration(LifetimeDuration.oneMinute)), AlertChord("0")),
        AlertShortcut(.lifetime(.untilQuit), AlertChord("q")),
        AlertShortcut(.lifetime(.untilLogout), AlertChord("l")),
        AlertShortcut(.lifetime(.untilRestart), AlertChord("r")),
        AlertShortcut(.toggleProfile, AlertChord("p"))
    ]

    /// The two that answer. Their keys with Command and Option always work.
    static var answers: [AlertShortcut] {
        all.filter { if case .answer = $0.intent { true } else { false } }
    }

    /// The key as the Allow and Deny tooltips name it: "Return", "Esc", "⌘Return" or "⌥Return".
    static func keyName(for action: Action, confirmWithReturnAndEscape: Bool) -> String? {
        guard let row = all.first(where: { $0.intent == .answer(action) }) else { return nil }
        let chord = row.chord(confirmWithReturnAndEscape: confirmWithReturnAndEscape)
        let prefix = chord.modifiers.contains(.command) ? "⌘" : chord.modifiers.contains(.option) ? "⌥" : ""
        return prefix + (chord.key == .escape ? "Esc" : tr("Return"))
    }
    /// The key as a sign on the button itself.
    static func keySign(for action: Action, confirmWithReturnAndEscape: Bool) -> String {
        confirmWithReturnAndEscape ? (action == .allow ? "↩" : "esc") : (action == .allow ? "⌘↩" : "⌥↩")
    }
}

extension AlertShortcut {
    /// Does what the key says on the alert in front: answers, sets the lifetime or toggles the profile limit.
    @MainActor func perform(on alerts: AlertCoordinator, hasActiveProfile: Bool, by press: AnswerPress) async {
        switch intent {
        case .answer(let action): await alerts.keyboardConfirm(action, by: press)
        case .lifetime(let option):
            // Only what the menu offers: a question that came too late cannot be answered once.
            guard let request = alerts.queue.current, alerts.queue.lifetimes(for: request).joined().contains(option) else { return }
            alerts.queue.pick(option)
        case .toggleProfile: if hasActiveProfile { alerts.queue.choice.onlyInActiveProfile.toggle() }
        }
    }
}
