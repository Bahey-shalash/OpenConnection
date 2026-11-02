import PolicyCore
import Testing

@testable import OpenConnectionKit

/// BUG-CFG-01: finishing or skipping the tour used to write Silent Allow whenever the mode page had been passed.
@MainActor struct TourModeChoiceTests {
    @Test("finishing the tour without picking a mode keeps the current mode", arguments: [OperationMode.interactive, .silentAllow, .silentDeny])
    func finishingTheTourWithoutPickingAModeKeepsTheCurrentMode(mode: OperationMode) {
        let model = AppGraph.testing()
        model.controls.operationMode = mode
        TourModeChoice().apply(to: model.controls)
        #expect(model.controls.operationMode == mode, "\(mode) must survive a tour that never chose a mode")
    }

    @Test("the mode page shows the mode in force until the user picks one")
    func modePageShowsTheModeInForceUntilTheUserPicksOne() {
        var choice = TourModeChoice()
        #expect(choice.selected(current: .silentDeny) == .silentDeny)
        choice.pick(.silentAllow)
        #expect(choice.selected(current: .silentDeny) == .silentAllow)
    }

    @Test("a mode picked in the tour is applied")
    func modePickedInTheTourIsApplied() {
        let model = AppGraph.testing()
        #expect(model.controls.operationMode == .interactive)
        var choice = TourModeChoice()
        choice.pick(.silentAllow)
        choice.apply(to: model.controls)
        #expect(model.controls.operationMode == .silentAllow)
    }
}
