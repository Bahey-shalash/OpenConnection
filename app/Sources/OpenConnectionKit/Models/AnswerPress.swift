import Accessibility
import AppKit
import Clocks
import Darwin

/// The press of a button that would let traffic through, and whether it counts. A program with the Accessibility permission can move the pointer,
/// type and press buttons, so it could answer the question about itself. Blocking is always heard. Letting through takes a person's own click or
/// key, or the assistive technology they use to press buttons (S-03 of the December 2026 audit, invariants F40).
public struct AnswerPress: Equatable, Sendable {
    /// Who made a click or a key.
    enum Sender: Equatable, Sendable {
        /// A mouse, a trackpad or a keyboard: no program put the event there.
        case person
        /// A part of macOS that clicks and types for somebody who cannot, such as Switch Control.
        case assistant
        case program
    }
    /// A click, or a key that presses a button.
    struct Input: Equatable, Sendable {
        let sender: Sender
        /// In uptime.
        let time: TimeInterval
    }
    /// How long a click or key can stand behind a press. Pressing a button through the accessibility interface makes no event, and the one before
    /// it is then still the app's current one.
    static let inputLasts: TimeInterval = 1

    /// The app's current event, when it is a click or a key that presses a button.
    let input: Input?
    /// The time of the press, in uptime.
    let time: TimeInterval
    /// Whether macOS names an assistive technology as the one that presses, or one that presses buttons is switched on.
    let isAssisted: Bool

    /// `used` is the time of the click or key that counted last: one click answers one question.
    func mayLetThrough(programsMay: Bool, used: TimeInterval?) -> Bool {
        if programsMay { return true }
        guard let input, input.time != used, time - input.time <= Self.inputLasts else { return isAssisted }
        return input.sender != .program
    }
}

// MARK: what macOS says about the press

extension AnswerPress {
    /// The press that is being handled. Ask in the button's action itself: a moment later another event has taken this one's place.
    @MainActor static func current() -> AnswerPress {
        let named = AccessibilityRequest.current.map { assistiveTechnologies.contains($0.technology) } ?? false
        return AnswerPress(
            input: NSApplication.shared.currentEvent.flatMap(Input.init), time: SystemClock().uptime(), isAssisted: named || assistantIsOn)
    }
    private static let assistiveTechnologies: Set<AccessibilityTechnology> = [.voiceOver, .switchControl, .voiceControl, .fullKeyboardAccess]
    /// macOS has no question for Full Keyboard Access, but its helper runs only while it is on. Voice Control cannot be asked for either: it is
    /// known by its name in the request, or by the clicks it makes.
    @MainActor private static var assistantIsOn: Bool {
        let workspace = NSWorkspace.shared
        return workspace.isVoiceOverEnabled || workspace.isSwitchControlEnabled
            || NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.KeyboardAccessAgent")
                .contains { $0.bundleURL?.path.hasPrefix("/System/") == true }
    }
}

extension AnswerPress.Input {
    /// Nil for an event that presses no button.
    init?(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown, .leftMouseUp: break
        case .keyDown, .keyUp: guard Self.pressingKeys.contains(event.keyCode) else { return nil }
        default: return nil
        }
        let process = event.cgEvent.map { $0.getIntegerValueField(.eventSourceUnixProcessID) }
        self.init(sender: AnswerPress.Sender(process: process), time: event.timestamp)
    }
    /// Return, Space and Enter.
    private static let pressingKeys: Set<UInt16> = [36, 49, 76]
}

extension AnswerPress.Sender {
    /// `process` is the one that posted the event: 0 for none, nil when the event does not say.
    init(process: Int64?, path: (pid_t) -> String? = Self.executable) {
        guard process != 0 else {
            self = .person
            return
        }
        let path = process.flatMap(pid_t.init(exactly:)).flatMap(path) ?? ""
        self = Self.assistants.contains { path.hasPrefix($0) } ? .assistant : .program
    }
    /// VoiceOver, Switch Control with the Accessibility Keyboard, Dwell Control, Full Keyboard Access, Voice Control and the servers they share.
    /// macOS lets nobody change what lies under /System, so the place is proof enough. System Events is not here: it presses for any script.
    private static let assistants = [
        "/System/Library/CoreServices/VoiceOver.app/", "/System/Library/Input Methods/Assistive Control.app/",
        "/System/Library/CoreServices/Dwell Control.app/", "/System/Library/CoreServices/KeyboardAccessAgent.app/",
        "/System/Library/Input Methods/DictationIM.app/", "/System/Library/CoreServices/AccessibilityUIServer.app/",
        "/System/Library/CoreServices/UniversalAccessControl.app/"
    ]
    private static func executable(of process: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(process, &buffer, UInt32(buffer.count))
        return length > 0 ? String(decoding: buffer.prefix(Int(length)).map(UInt8.init(bitPattern:)), as: UTF8.self) : nil
    }
}
