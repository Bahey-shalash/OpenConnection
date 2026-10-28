import XCTest

@testable import OpenConnectionKit

/// BUG-ACT-04, BUG-CFG-06: a request for Rules stays on the model until the main window consumes it, so a window that is
/// created by the request itself still receives it. (The window's `onAppear` consuming it needs the VM.)
@MainActor final class MainWindowNavigationTests: XCTestCase {
    func testShowRulesKeepsTheSearchAndThePageOnTheModel() {
        let model = AppModel(notifier: RecordingNotifier())
        model.showRules(for: "curl")
        XCTAssertEqual(model.ruleSearchRequest, "curl")
        XCTAssertEqual(model.navigation?.target, .rules(.all))
    }
    func testALinkRequestIsAlsoKeptUntilTheWindowTakesIt() throws {
        let model = AppModel(notifier: RecordingNotifier())
        model.windowOpener = { _ in }
        _ = model.handle(try XCTUnwrap(URL(string: "openconnection://configuration/show-rules?filter=denied")))
        XCTAssertNotNil(model.navigation, "set before the window opens and still there when it appears")
    }
}
