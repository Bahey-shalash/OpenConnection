import Observation
@testable import OpenConnectionKit
import Foundation
import Testing

/// A connection alert opens its window in front: a hidden app is brought forward, so the alert is seen.
@MainActor struct AlertWindowPresenterTests {
    @MainActor @Observable final class Source { var kind: AlertKind? }

    @Test("an alert already waiting at attach is brought forward")
    func alertAlreadyWaitingAtAttachIsBroughtForward() {
        var opened: [String] = []
        var forward = 0
        let presenter = AlertWindowPresenter(kind: { .connection }, bringForward: { forward += 1 })
        presenter.attach(open: { opened.append($0) }, dismiss: { _ in })
        #expect(opened == [AlertWindowPresenter.windowID])
        #expect(forward == 1, "opened, then brought forward")
        presenter.attach(open: { opened.append($0) }, dismiss: { _ in })
        #expect(forward == 1, "attaching again does not reopen the window")
    }

    @Test("a later alert is brought forward and no alert does nothing")
    func laterAlertIsBroughtForwardAndNoAlertDoesNothing() async {
        let source = Source()
        var opened = 0
        var forward = 0
        let presenter = AlertWindowPresenter(kind: { source.kind }, bringForward: { forward += 1 })
        presenter.attach(open: { _ in opened += 1 }, dismiss: { _ in })
        #expect(forward == 0)
        source.kind = .connection
        await until("the presenter brings the window forward") { forward == 1 }
        #expect(opened == 1)
        #expect(forward == 1)
    }
}
