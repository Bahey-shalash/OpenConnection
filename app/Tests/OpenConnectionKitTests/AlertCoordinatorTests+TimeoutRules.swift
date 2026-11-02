import PolicyCore
import Testing
@testable import OpenConnectionKit

/// The rules an alert's timeout makes carry a marker, so the Alert Timeout suggestions list them and no other rule.
extension AlertCoordinatorTests {
    /// Pins invariants.md D15: the notes marker `Created automatically after the alert timed out.`, which the rule query matches.
    @Test("rules made by the alert timeout are marked")
    func rulesMadeByTheAlertTimeoutAreMarked() async {
        let store = makeStore()
        store.settings.alert.timeoutEnabled = true
        store.settings.alert.timeoutSeconds = 1
        store.settings.alert.timeoutAction = .allow
        let c = AlertCoordinator()
        let source = FakeSource([sampleRequest()])
        c.context.source = source
        c.context.authoring = store.repository
        c.context.settings = { store.settings.alert }
        await c.refresh()
        await c.tick()
        #expect(RuleQuery.rules(in: store.repository, item: .suggestion(.alertTimeout)).count == 1, "the timer's rule is in the Alert Timeout suggestions")
        // A rule the user made by hand is not.
        let c2 = AlertCoordinator()
        c2.context.source = FakeSource([sampleRequest(host: "b.example.org")])
        c2.context.authoring = store.repository
        c2.context.settings = { store.settings.alert }
        await c2.refresh()
        c2.countdown.cancel()
        c2.queue.choice.lifetime = .forever
        await c2.submit(.allow)
        #expect(store.rules.count == 2)
        #expect(RuleQuery.rules(in: store.repository, item: .suggestion(.alertTimeout)).count == 1)
    }
}
