import Observation
import XCTest

@testable import OpenConnectionKit

/// A connection alert opens its window in front: a hidden app is brought forward, so the alert is seen.
@MainActor final class AlertWindowPresenterBringsForwardTests: XCTestCase {
    @MainActor @Observable final class Source { var kind: AlertKind? }

    func testAnAlertAlreadyWaitingAtAttachIsBroughtForward() {
        var opened: [String] = []
        var forward = 0
        let presenter = AlertWindowPresenter(kind: { .connection }, bringForward: { forward += 1 })
        presenter.attach(open: { opened.append($0) }, dismiss: { _ in })
        XCTAssertEqual(opened, [AlertWindowPresenter.windowID])
        XCTAssertEqual(forward, 1, "opened, then brought forward")
        presenter.attach(open: { opened.append($0) }, dismiss: { _ in })
        XCTAssertEqual(forward, 1, "attaching again does not reopen the window")
    }
    func testALaterAlertIsBroughtForwardAndNoAlertDoesNothing() async {
        let source = Source()
        var opened = 0
        var forward = 0
        let presenter = AlertWindowPresenter(kind: { source.kind }, bringForward: { forward += 1 })
        presenter.attach(open: { _ in opened += 1 }, dismiss: { _ in })
        XCTAssertEqual(forward, 0)
        source.kind = .connection
        for _ in 0..<100 where forward == 0 { try? await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(opened, 1)
        XCTAssertEqual(forward, 1)
    }
}
