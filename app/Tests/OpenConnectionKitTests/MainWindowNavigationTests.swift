import XCTest

@testable import OpenConnectionKit

/// BUG-ACT-04, BUG-CFG-06: a request for Rules stays on the model until the main window consumes it, so a window that is
/// created by the request itself still receives it. (The window's `onAppear` consuming it needs the VM.)
@MainActor final class MainWindowNavigationTests: XCTestCase {
    func testShowRulesKeepsTheSearchAndThePageOnTheModel() {
        let model = AppGraph.testing(notifier: RecordingNotifier())
        model.navigator.showRules(for: "curl")
        XCTAssertEqual(model.navigator.pending, .rules(.all, search: "curl"))
    }
    func testALinkRequestIsAlsoKeptUntilTheWindowTakesIt() throws {
        let model = AppGraph.testing(notifier: RecordingNotifier())
        model.navigator.windowOpener = { _ in }
        _ = model.navigator.handle(try XCTUnwrap(URL(string: "openconnection://configuration/show-rules?filter=denied")))
        XCTAssertNotNil(model.navigator.pending, "set before the window opens and still there when it appears")
    }
}
