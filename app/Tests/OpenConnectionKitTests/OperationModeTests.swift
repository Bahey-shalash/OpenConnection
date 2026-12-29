import PolicyCore
import Testing

@testable import OpenConnectionKit

/// The modes the pickers offer, each with its words.
struct OperationModeTests {
    @Test("the mode pickers offer every mode in order, each with a word, a symbol and a promise")
    func modePickersOfferEveryModeInOrderEachWithAWordASymbolAndAPromise() {
        #expect(OperationMode.allCases == [.interactive, .silentAllow, .silentDeny])
        #expect(OperationMode.allCases.map(\.shortTitle) == ["Ask", "Allow", "Block"])
        #expect(OperationMode.allCases.map(\.symbol) == ["bell.fill", "checkmark", "hand.raised.fill"])
        #expect(Action.allCases == [.allow, .deny, .ask])
    }
}
