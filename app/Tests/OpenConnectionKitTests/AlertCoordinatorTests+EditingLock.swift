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
}
