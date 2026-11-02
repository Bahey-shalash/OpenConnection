import Foundation
import Testing
@testable import OpenConnectionKit

/// BUG-ACT-01: the alert window opens and closes with the alerts, from the model and not from the menu bar label.
extension NavigatorTests {
    @Test("the alert window opens and closes as alerts come and go, without the menu bar label")
    func alertWindowOpensAndClosesAsAlertsComeAndGoWithoutTheMenuBarLabel() async {
        let model = AppGraph.testing(notifier: RecordingNotifier())
        var opened: [String] = []
        var dismissed: [String] = []
        model.navigator.attachWindows(open: { opened.append($0) }, dismiss: { dismissed.append($0) })
        #expect(opened == [], "no alert, no window")
        let general = GeneralAlert(title: "Subscription", message: "Updated")
        model.alerts.queue.post(general)
        await until("the alert window opens") { !opened.isEmpty }
        #expect(opened == ["alert"])
        model.alerts.enqueue(sampleRequest())
        // The presenter reacts to the change in a task of its own; nothing reports that it has looked, so let the main actor drain.
        for _ in 0..<20 { await Task.yield() }
        #expect(opened == ["alert"], "a second alert behind the first does not reopen the window")
        model.alerts.queue.dismissGeneral(general.id)
        model.alerts.dismissCurrent()
        await until("the alert window closes") { !dismissed.isEmpty }
        #expect(dismissed == ["alert"], "the window closes when no alert is left")
    }

    @Test("an alert already waiting opens its window when the window actions attach")
    func alertAlreadyWaitingOpensItsWindowWhenTheWindowActionsAttach() {
        let model = AppGraph.testing(notifier: RecordingNotifier())
        var opened: [String] = []
        model.alerts.enqueue(sampleRequest())
        model.navigator.attachWindows(open: { opened.append($0) }, dismiss: { _ in })
        #expect(opened == ["alert"])
        model.navigator.attachWindows(open: { opened.append($0) }, dismiss: { _ in })
        #expect(opened == ["alert"], "a window attaching again does not reopen the alert window")
    }
}
