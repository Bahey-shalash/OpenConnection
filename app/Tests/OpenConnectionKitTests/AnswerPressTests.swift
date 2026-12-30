import AppKit
import Testing

@testable import OpenConnectionKit

extension AnswerPress {
    /// A person's click or key, another one each time.
    static var person: AnswerPress { made(by: .person) }
    static func made(by sender: Sender, age: TimeInterval = 0, assisted: Bool = false) -> AnswerPress {
        let now = ProcessInfo.processInfo.systemUptime
        return AnswerPress(input: Input(sender: sender, time: now - age), time: now, isAssisted: assisted)
    }
    /// A button pressed through the accessibility interface: there is no click and no key.
    static func withoutInput(assisted: Bool = false) -> AnswerPress { AnswerPress(input: nil, time: 100, isAssisted: assisted) }
}

/// Which press lets something through (S-03 of the December 2026 audit: a program with the Accessibility permission could press Allow itself).
struct AnswerPressTests {
    @Test("a person's click counts, a program's does not, and no click at all is a program too")
    func whoseClickCounts() {
        #expect(AnswerPress.person.mayLetThrough(programsMay: false, used: nil))
        #expect(!AnswerPress.made(by: .program).mayLetThrough(programsMay: false, used: nil))
        #expect(!AnswerPress.withoutInput().mayLetThrough(programsMay: false, used: nil))
    }

    @Test("assistive technology counts, with a click of its own or without one")
    func assistiveTechnologyCounts() {
        #expect(AnswerPress.made(by: .assistant).mayLetThrough(programsMay: false, used: nil))
        #expect(AnswerPress.withoutInput(assisted: true).mayLetThrough(programsMay: false, used: nil))
        #expect(!AnswerPress.made(by: .program, assisted: true).mayLetThrough(programsMay: false, used: nil), "VoiceOver does not vouch for other programs")
    }

    @Test("an old click, or one that answered already, does not stand behind another press")
    func aClickCountsOnceAndNotForLong() {
        let old = AnswerPress.made(by: .person, age: AnswerPress.inputLasts + 0.1)
        #expect(!old.mayLetThrough(programsMay: false, used: nil))
        let press = AnswerPress.person
        #expect(!press.mayLetThrough(programsMay: false, used: press.input?.time))
        #expect(AnswerPress.made(by: .person, age: 5, assisted: true).mayLetThrough(programsMay: false, used: nil))
    }

    @Test("the switch in Settings lets every press count")
    func theSwitchLetsEveryPressCount() {
        for press in [AnswerPress.made(by: .program), .withoutInput(), .person] { #expect(press.mayLetThrough(programsMay: true, used: press.input?.time)) }
    }

    @Test("the process behind an event says who made it")
    func theProcessBehindAnEvent() {
        func sender(_ process: Int64?, _ path: String? = nil) -> AnswerPress.Sender { AnswerPress.Sender(process: process) { _ in path } }
        #expect(sender(0) == .person)
        #expect(sender(nil) == .program, "an event that does not say is no proof")
        #expect(sender(7) == .program, "a process that has gone")
        #expect(sender(7, "/usr/bin/osascript") == .program)
        #expect(sender(7, "/System/Library/CoreServices/System Events.app/Contents/MacOS/System Events") == .program)
        #expect(sender(7, "/System/Library/CoreServices/VoiceOver.app/Contents/MacOS/VoiceOver") == .assistant)
        #expect(sender(7, "/Applications/System/Library/CoreServices/VoiceOver.app/Contents/MacOS/VoiceOver") == .program)
    }

    /// Made here and never sent. An event of this process carries its number, as one that another program posts carries that program's.
    @Test("a click or key that a program made is known as such, and other events press nothing")
    func eventsThatAProgramMade() throws {
        func key(_ code: UInt16) throws -> NSEvent { try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true).flatMap(NSEvent.init)) }
        #expect(try AnswerPress.Input(key(36))?.sender == .program)
        #expect(try AnswerPress.Input(key(0)) == nil, "the letter A presses no button")
        let hardware = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: true))
        hardware.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        #expect(try AnswerPress.Input(#require(NSEvent(cgEvent: hardware)))?.sender == .person)
        func mouse(_ type: CGEventType) throws -> NSEvent {
            try #require(CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: .zero, mouseButton: .left).flatMap(NSEvent.init))
        }
        #expect(try AnswerPress.Input(mouse(.leftMouseUp))?.sender == .program)
        #expect(try AnswerPress.Input(mouse(.mouseMoved)) == nil)
    }
}
