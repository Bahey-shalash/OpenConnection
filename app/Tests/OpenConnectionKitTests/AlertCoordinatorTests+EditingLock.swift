import Foundation
import PolicyCore
import Testing
@testable import OpenConnectionKit

/// An alert answered while rule editing is locked.
extension AlertCoordinatorTests {
    /// Pins invariants.md F30: an alert answered while locked still sends its verdict and reports that the rule was not saved.
    @Test("an alert answered while rule editing is locked still sends its verdict")
    func alertAnsweredWhileRuleEditingIsLockedStillSendsItsVerdict() async throws {
        let store = makeStore()
        store.settings.security.allowRuleEditing = false
        let source = FakeSource([sampleRequest()])
        let alerts = AlertCoordinator()
        alerts.context.source = source
        alerts.context.authoring = store.repository
        alerts.context.settings = { store.settings.alert }
        await alerts.refresh()
        alerts.queue.choice.lifetime = .forever
        await alerts.submit(.allow)
        let answers = await source.answers.map(\.1)
        #expect(answers == [.allow])
        #expect(store.rules.isEmpty)
        #expect(alerts.status.lowercased().contains("not saved") || alerts.status.lowercased().contains("editing"), "\(alerts.status)")
    }

    /// The service keeps the rules but does not read the lock, so the app must not send it one.
    @Test("rule editing locked, the service gets the verdict and no rule")
    func theServiceGetsNoRuleWhileRuleEditingIsLocked() async throws {
        let store = makeStore()
        store.settings.security.allowRuleEditing = false
        let source = RuleStoringSource([sampleRequest()])
        let alerts = AlertCoordinator()
        alerts.context.source = source
        alerts.context.authoring = store.repository
        alerts.context.settings = { store.settings.alert }
        await alerts.refresh()
        alerts.queue.choice.lifetime = .forever
        await alerts.submit(.allow)
        let sent = await source.received
        #expect(sent.map(\.0) == [.allow])
        #expect(sent.map(\.1) == [nil])
        #expect(alerts.status.contains("not saved"), "\(alerts.status)")
        #expect(alerts.receipt?.ruleID == nil)
    }

    /// The question promised "Ends when … quits", and each answer then ended in a red line.
    @Test("with rule editing locked, a question offers only what an answer can do: count once")
    func aLockedQuestionOffersOnce() async throws {
        let store = makeStore()
        store.settings.security.allowRuleEditing = false
        let alerts = AlertCoordinator()
        alerts.context.source = FakeSource([sampleRequest(), sampleRequest(host: "b.example.org")])
        alerts.context.authoring = store.repository
        alerts.context.settings = { store.settings.alert }
        await alerts.refresh()
        #expect(alerts.queue.choice.lifetime == .once)
        #expect(alerts.queue.lifetimes(for: try #require(alerts.queue.current)) == [[.once]])
        await alerts.submit(.allow)
        #expect(alerts.receipt?.unsaved == nil, "nothing was to be saved")
        #expect(alerts.status == tr("Allowed %@ to %@.", "curl", "files.example.org"))
        // Turned on again, the next question has them all.
        store.settings.security.allowRuleEditing = true
        #expect(alerts.queue.lifetimes(for: try #require(alerts.queue.current)).joined().contains(.forever))
    }

    @Test("a question about an app that has quit does not offer to last until it quits")
    func anAppThatHasQuitCannotQuit() async {
        func request(id: UUID, ended: Bool) -> AlertRequest {
            AlertRequest(
                id: id, flowID: "f", processPath: "/usr/bin/curl", remoteAddress: "203.0.113.7", remotePort: 443, serviceFillsTokens: true, processEnded: ended)
        }
        let id = UUID()
        let source = FakeSource([request(id: id, ended: false)])
        let c = AlertCoordinator()
        c.context.source = source
        await c.refresh()
        #expect(c.queue.choice.lifetime == .untilQuit)
        await source.set([request(id: id, ended: true)])
        await c.refresh()
        #expect(c.queue.choice.lifetime == .once, "it was chosen while the app still ran")
        #expect(!AlertRuleBuilder.lifetimes(for: request(id: id, ended: true)).contains(.untilQuit))
    }
}

extension FakeSource {
    fileprivate func set(_ requests: [AlertRequest]) { self.requests = requests }
}
