import XCTest
import PolicyCore
@testable import OpenConnectionKit

/// BUG-CFG-01: finishing or skipping the tour used to write Silent Allow whenever the mode page had been passed.
@MainActor final class WelcomeTourKeepsTheModeTests: XCTestCase {
    func testFinishingTheTourWithoutPickingAModeKeepsTheCurrentMode() {
        for mode in [OperationMode.interactive, .silentAllow, .silentDeny] {
            let model = AppModel()
            model.operationMode = mode
            TourModeChoice().apply(to: model)
            XCTAssertEqual(model.operationMode, mode, "\(mode) must survive a tour that never chose a mode")
        }
    }
    func testTheModePageShowsTheModeInForceUntilTheUserPicksOne() {
        var choice = TourModeChoice()
        XCTAssertEqual(choice.selected(current: .silentDeny), .silentDeny)
        choice.pick(.silentAllow)
        XCTAssertEqual(choice.selected(current: .silentDeny), .silentAllow)
    }
    func testAModePickedInTheTourIsApplied() {
        let model = AppModel()
        XCTAssertEqual(model.operationMode, .interactive)
        var choice = TourModeChoice()
        choice.pick(.silentAllow)
        choice.apply(to: model)
        XCTAssertEqual(model.operationMode, .silentAllow)
    }
}
