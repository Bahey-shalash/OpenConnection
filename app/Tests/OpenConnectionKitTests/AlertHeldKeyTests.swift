@testable import OpenConnectionKit
import Testing

/// A held Return or Escape does not answer the alert (`AlertHeldKeyGuard`). The live check is in the test VM: SwiftUI's shortcuts cannot run here.
struct AlertHeldKeyTests {
    @Test("a repeat of Return, Enter or Escape is a held key", arguments: [UInt16(36), 76, 53])
    func repeatsOfAnswerKeysAreHeld(keyCode: UInt16) {
        #expect(AlertHeldKey.isHeldAnswerKey(keyCode: keyCode, isRepeat: true))
    }
    @Test("a fresh press of Return, Enter or Escape still answers", arguments: [UInt16(36), 76, 53])
    func pressesOfAnswerKeysAreNotHeld(keyCode: UInt16) {
        #expect(!AlertHeldKey.isHeldAnswerKey(keyCode: keyCode, isRepeat: false))
    }
    @Test("other keys may repeat, so text in the notes field still types")
    func otherKeysMayRepeat() {
        #expect(!AlertHeldKey.isHeldAnswerKey(keyCode: 0, isRepeat: true))
    }
}
