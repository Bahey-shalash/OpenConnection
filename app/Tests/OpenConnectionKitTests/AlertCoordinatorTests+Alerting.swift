import Foundation
import PolicyCore
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// How the coordinator raises, orders and ends alerts: minimising, the timeout and its notice, notifications, a program that ended, and which kind comes next.
extension AlertCoordinatorTests {
    @Test("an alert can be minimised and Keep Minimized survives the next alert")
    func alertCanBeMinimisedAndKeepMinimizedSurvivesTheNextAlert() async {
        let (c, _, _, _, _) = await coordinatorWithNotifier([sampleRequest(host: "a.example.com"), sampleRequest(host: "b.example.com")])
        #expect(!c.queue.isMinimized)
        c.queue.minimize()
        #expect(c.queue.isMinimized)
        c.queue.choice.lifetime = .once
        await c.submit(.allow)
        #expect(!c.queue.isMinimized, "a new alert opens expanded unless Keep Minimized is on")
        c.queue.keepMinimized = true
        c.queue.minimize()
        c.queue.choice.lifetime = .once
        c.enqueue(sampleRequest(host: "c.example.com"))
        await c.submit(.deny)
        #expect(c.queue.isMinimized, "Keep Minimized survives the next alert")
        c.queue.restore()
        #expect(!c.queue.isMinimized)
    }

    @Test("the timeout counts down, notifies and can be cancelled")
    func timeoutCountsDownNotifiesAndCanBeCancelled() async {
        let store = makeStore()
        store.settings.alert.timeoutEnabled = true
        store.settings.alert.timeoutSeconds = 2
        store.settings.alert.timeoutAction = .allow
        let (c, _, _, _, n) = await coordinatorWithNotifier([sampleRequest()], store: store)
        #expect(c.countdown.remainingSeconds == 2)
        #expect(c.countdown.totalSeconds == 2)
        await c.tick()
        #expect(c.countdown.remainingSeconds == 1)
        await c.tick()
        #expect(c.queue.pending.isEmpty)
        #expect(c.autoDecisions.first?.action == .allow)
        #expect(n.posted.last?.title == "Connection allowed automatically")
        c.enqueue(sampleRequest())
        c.countdown.cancel()
        await c.tick()
        await c.tick()
        #expect(c.queue.pending.count == 1, "Cancel Automatic Confirmation stops the timer")
    }

    @Test("a notification is posted only when the app is not active and notifications are on")
    func notificationIsPostedOnlyWhenTheAppIsNotActiveAndNotificationsAreOn() async {
        let clock = ManualClock()
        let store = makeStore(clock)
        let c = AlertCoordinator()
        let n = RecordingNotifier()
        c.context.notifier = n
        c.context.clock = clock
        c.context.settings = { store.settings.alert }
        c.context.appIsActive = { true }
        c.enqueue(sampleRequest(host: "a.example.com"))
        #expect(n.posted.isEmpty)
        c.context.appIsActive = { false }
        c.enqueue(sampleRequest(host: "b.example.com"))
        #expect(n.posted.count == 1)
        #expect(n.posted[0].title == "An app wants to connect")
        #expect(n.posted[0].body.contains("b.example.com"))
        c.context.notificationsEnabled = { _ in false }
        c.enqueue(sampleRequest(host: "c.example.com"))
        #expect(n.posted.count == 1)
    }

    @Test("a program that ended cancels the sibling attempts")
    func programThatEndedCancelsTheSiblingAttempts() async {
        func req(_ host: String, _ instance: String) -> AlertRequest {
            AlertRequest(
                flowID: UUID().uuidString, processPath: "/usr/bin/curl", remoteAddress: "203.0.113.1", remotePort: 443, verifiedHostnames: [host],
                processInstanceID: instance)
        }
        let (c, _, _, _, _) = await coordinatorWithNotifier([req("a.example.com", "p1"), req("b.example.com", "p1"), req("c.example.com", "p2")])
        #expect(!c.cancellation.isTerminated(c.queue.current!))
        c.cancellation.processDidTerminate("p1")
        #expect(c.cancellation.isTerminated(c.queue.current!))
        #expect(c.cancellation.siblings(of: c.queue.current!).count == 1)
        c.cancelCurrent(all: true)
        #expect(c.queue.pending.count == 1)
        #expect(c.queue.current?.processInstanceID == "p2")
        #expect(c.status.contains("Cancelled 2"))
        c.enqueue(req("d.example.com", "p3"))
        c.cancellation.processDidTerminate("p2")
        c.cancelCurrent()
        #expect(c.queue.pending.count == 1, "single cancel leaves other processes")
    }

    @Test("a connection alert comes first, then a general one, then the new-network question")
    func connectionAlertComesFirstThenAGeneralOneThenTheNewNetworkQuestion() async {
        let (c, _, _, _, _) = await coordinatorWithNotifier([])
        var network = true
        c.context.newNetworkPending = { network }
        #expect(c.queue.nextKind == .newNetwork)
        let g = GeneralAlert(title: "Daemon", message: "Cannot connect")
        c.queue.post(g)
        #expect(c.queue.nextKind == .general)
        c.enqueue(sampleRequest())
        #expect(c.queue.nextKind == .connection, "connection alerts come first")
        c.queue.choice.lifetime = .once
        await c.submit(.allow)
        #expect(c.queue.nextKind == .general)
        c.queue.dismissGeneral(g.id)
        #expect(c.queue.nextKind == .newNetwork)
        network = false
        #expect(c.queue.nextKind == nil)
    }
}
