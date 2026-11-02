import PolicyCore
import Testing

@testable import OpenConnectionKit

/// The modes the pickers offer, each with the verdict it stands for.
struct OperationModeTests {
    @Test("the mode pickers offer every mode in order and each mode has a verdict")
    func modePickersOfferEveryModeInOrderAndEachModeHasAVerdict() {
        #expect(OperationMode.allCases == [.interactive, .silentAllow, .silentDeny])
        #expect(OperationMode.allCases.map(\.verdict) == [.ask, .allow, .deny])
        #expect(OperationMode.allCases.map(\.shortTitle) == ["Ask", "Allow", "Block"])
        #expect(OperationMode.allCases.map(\.symbol) == ["bell.fill", "checkmark", "hand.raised.fill"])
        #expect(Action.allCases == [.allow, .deny, .ask])
    }
}
