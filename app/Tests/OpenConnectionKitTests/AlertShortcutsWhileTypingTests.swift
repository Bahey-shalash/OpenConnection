import XCTest
@testable import OpenConnectionKit

final class AlertShortcutsWhileTypingTests: XCTestCase {
    func testPlainLetterShortcutsDoNotAnswerWhileATextFieldIsFocused() {
        XCTAssertFalse(AlertShortcutPolicy.isEnabled(hasModifier: false, textFieldFocused: true))
    }
    func testPlainLetterShortcutsWorkWhenNoTextFieldIsFocused() {
        XCTAssertTrue(AlertShortcutPolicy.isEnabled(hasModifier: false, textFieldFocused: false))
    }
    func testModifierShortcutsStillWorkWhileATextFieldIsFocused() {
        XCTAssertTrue(AlertShortcutPolicy.isEnabled(hasModifier: true, textFieldFocused: true))
        XCTAssertTrue(AlertShortcutPolicy.isEnabled(hasModifier: true, textFieldFocused: false))
    }
}
