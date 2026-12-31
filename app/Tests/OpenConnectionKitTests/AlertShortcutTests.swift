import PolicyCore
import PortsTestSupport
import SwiftUI
@testable import OpenConnectionKit
import Foundation
import Testing

/// Every key of the connection alert and what it does: the table, the rule that a plain key is typing while a text field has focus, and the
/// rule that a key answer is ignored for the first second.
@MainActor struct AlertShortcutTests {
    private struct Expected {
        let intent: AlertShortcutIntent
        let withReturnAndEscape: AlertChord
        let withoutReturnAndEscape: AlertChord
    }

    private let expected: [Expected] = [
        Expected(intent: .answer(.allow), withReturnAndEscape: AlertChord(.return), withoutReturnAndEscape: AlertChord(.return, .command)),
        Expected(intent: .answer(.deny), withReturnAndEscape: AlertChord(.escape), withoutReturnAndEscape: AlertChord(.return, .option)),
        Expected(intent: .lifetime(.forever), withReturnAndEscape: AlertChord("f"), withoutReturnAndEscape: AlertChord("f")),
        Expected(intent: .lifetime(.once), withReturnAndEscape: AlertChord("o"), withoutReturnAndEscape: AlertChord("o")),
        Expected(intent: .lifetime(.duration(LifetimeDuration.oneMinute)), withReturnAndEscape: AlertChord("0"), withoutReturnAndEscape: AlertChord("0")),
        Expected(intent: .lifetime(.untilQuit), withReturnAndEscape: AlertChord("q"), withoutReturnAndEscape: AlertChord("q")),
        Expected(intent: .lifetime(.untilLogout), withReturnAndEscape: AlertChord("l"), withoutReturnAndEscape: AlertChord("l")),
        Expected(intent: .lifetime(.untilRestart), withReturnAndEscape: AlertChord("r"), withoutReturnAndEscape: AlertChord("r")),
        Expected(intent: .toggleProfile, withReturnAndEscape: AlertChord("p"), withoutReturnAndEscape: AlertChord("p"))
    ]

    @Test("the table holds every key and its action")
    func tableHoldsEveryKeyAndItsAction() {
        #expect(AlertShortcut.all.count == expected.count)
        for (row, want) in zip(AlertShortcut.all, expected) {
            #expect(row.intent == want.intent)
            #expect(row.chord(confirmWithReturnAndEscape: true) == want.withReturnAndEscape, "\(row.intent) with Return and Escape")
            #expect(row.chord(confirmWithReturnAndEscape: false) == want.withoutReturnAndEscape, "\(row.intent) without")
        }
        let strictKeys = AlertShortcut.all.map { $0.chord(confirmWithReturnAndEscape: true) }
        #expect(strictKeys.count == Set(strictKeys.map { "\($0.key.character)\($0.modifiers.rawValue)" }).count, "no key does two things")
    }

    @Test("a plain key is typing while a text field has focus")
    func plainKeyIsTypingWhileATextFieldHasFocus() {
        for row in AlertShortcut.all {
            for strict in [true, false] {
                let plain = row.chord(confirmWithReturnAndEscape: strict).modifiers.isEmpty
                #expect(
                    row.isEnabled(confirmWithReturnAndEscape: strict, textFieldFocused: false, keysAnswer: true), "\(row.intent) works with no field focused")
                #expect(
                    row.isEnabled(confirmWithReturnAndEscape: strict, textFieldFocused: true, keysAnswer: true) == !plain,
                    "\(row.intent), strict \(strict): only a key with a modifier works while typing")
            }
        }
        // Return and Escape answer while no field is focused, and the modifier keys answer while typing.
        let allow = AlertShortcut.all[0]
        #expect(!allow.isEnabled(confirmWithReturnAndEscape: true, textFieldFocused: true, keysAnswer: true))
        #expect(allow.isEnabled(confirmWithReturnAndEscape: false, textFieldFocused: true, keysAnswer: true))
    }

    @Test("a plain key does nothing before the person turned to the question, one with Command or Option does")
    func plainKeysWaitForThePerson() {
        for row in AlertShortcut.all { #expect(!row.isEnabled(confirmWithReturnAndEscape: true, textFieldFocused: false, keysAnswer: false)) }
        #expect(AlertShortcut.answers.count == 2)
        #expect(AlertShortcut.answers.allSatisfy { !$0.withoutReturnAndEscape.modifiers.isEmpty }, "their other keys always count")
    }

    @Test("the keys answer once the person asked for the question, until the last one is gone")
    func keyboardFollowsThePerson() async {
        let (alerts, _) = await make(clock: ManualClock())
        #expect(!alerts.keyboard.answers)
        alerts.queue.minimize()
        alerts.bringUp()
        #expect(alerts.keyboard.answers)
        #expect(!alerts.queue.isMinimized, "Answer Now shows the question and not its badge")
        alerts.dismissCurrent()
        #expect(!alerts.keyboard.answers)
    }

    @Test("the answer tooltips name the keys")
    func answerTooltipsNameTheKeys() {
        #expect(AlertShortcut.keyName(for: .allow, confirmWithReturnAndEscape: true) == "Return")
        #expect(AlertShortcut.keyName(for: .deny, confirmWithReturnAndEscape: true) == "Esc")
        #expect(AlertShortcut.keyName(for: .allow, confirmWithReturnAndEscape: false) == "⌘Return")
        #expect(AlertShortcut.keyName(for: .deny, confirmWithReturnAndEscape: false) == "⌥Return")
        #expect(AlertShortcut.keyName(for: .ask, confirmWithReturnAndEscape: true) == nil)
    }

    private func make(clock: ManualClock) async -> (AlertCoordinator, FakeSource) {
        let store = makeStore(clock)
        let source = FakeSource([sampleRequest()])
        let alerts = AlertCoordinator()
        alerts.context.source = source
        alerts.context.authoring = store.repository
        alerts.context.clock = clock
        alerts.context.settings = { store.settings.alert }
        await alerts.refresh()
        return (alerts, source)
    }

    @Test("an answer key is ignored for the first second and a lifetime key is not")
    func answerKeyIsIgnoredForTheFirstSecondAndALifetimeKeyIsNot() async {
        let clock = ManualClock()
        let (alerts, source) = await make(clock: clock)
        await AlertShortcut.all[2].perform(on: alerts, hasActiveProfile: false, by: .person)
        #expect(alerts.queue.choice.lifetime == .forever, "a lifetime key works at once")
        await AlertShortcut.all[3].perform(on: alerts, hasActiveProfile: false, by: .person)
        #expect(alerts.queue.choice.lifetime == .once)
        await AlertShortcut.all[0].perform(on: alerts, hasActiveProfile: false, by: .person)
        clock.advance(by: 0.9)
        await AlertShortcut.all[0].perform(on: alerts, hasActiveProfile: false, by: .person)
        var answers = await source.answers.count
        #expect(answers == 0, "Allow by key does nothing before a second")
        clock.advance(by: 0.1)
        await AlertShortcut.all[1].perform(on: alerts, hasActiveProfile: false, by: .person)
        answers = await source.answers.count
        #expect(answers == 1, "Deny by key answers at one second")
        let answered = await source.answers.first?.1
        #expect(answered == .deny)
    }

    @Test("the profile key toggles the limit only with an active profile")
    func profileKeyTogglesTheLimitOnlyWithAnActiveProfile() async {
        let (alerts, _) = await make(clock: ManualClock())
        let profileKey = AlertShortcut.all[8]
        await profileKey.perform(on: alerts, hasActiveProfile: false, by: .person)
        #expect(!alerts.queue.choice.onlyInActiveProfile)
        await profileKey.perform(on: alerts, hasActiveProfile: true, by: .person)
        #expect(alerts.queue.choice.onlyInActiveProfile)
        await profileKey.perform(on: alerts, hasActiveProfile: true, by: .person)
        #expect(!alerts.queue.choice.onlyInActiveProfile)
    }

    @Test("a key picks only how long the menu lets an answer last", arguments: [true, false])
    func keysPickOnlyWhatTheMenuOffers(isLate: Bool) async throws {
        let alerts = AppGraph.testing().alerts
        alerts.enqueue(isLate ? sampleRequest().turnedLate() : sampleRequest())
        let offered = AlertRuleBuilder.lifetimes(for: try #require(alerts.queue.current))
        #expect(offered.contains(.once) != isLate && offered.contains(.untilQuit) != isLate)
        for row in AlertShortcut.all {
            guard case .lifetime(let option) = row.intent else { continue }
            let before = alerts.queue.choice.lifetime
            await row.perform(on: alerts, hasActiveProfile: false, by: .person)
            #expect(alerts.queue.choice.lifetime == (offered.contains(option) ? option : before))
        }
    }
}
