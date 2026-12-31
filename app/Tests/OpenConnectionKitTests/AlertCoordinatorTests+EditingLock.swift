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
}
