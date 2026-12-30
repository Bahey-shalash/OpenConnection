import PolicyCore
import PolicyWire
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// The revision the app holds is the one of the rules on screen, also when other writers and overlapping reloads come in between.
extension ConfigurationMirrorTests {
    @Test("a rule made elsewhere while a setting is saved appears")
    func aRuleMadeElsewhereWhileASettingIsSavedAppears() async {
        let backend = FakeBackend()
        await backend.setPush(false)
        let store = makeStore(ManualClock())
        await store.attach(backend)
        await backend.setRule(domainRule(.deny, "elsewhere.example.com", id: "elsewhere"))
        store.settings.alert.timeoutSeconds = 77
        await store.pushSettingsNow()
        #expect(store.rules.map(\.id) == ["elsewhere"])
        #expect(await backend.revision == store.knownRevision)
    }

    @Test("the answer of an older reload that arrives late is dropped")
    func theAnswerOfAnOlderReloadThatArrivesLateIsDropped() async {
        let backend = FakeBackend(rules: [domainRule(.deny, "new.example.com", id: "new")])
        await backend.setPush(false)
        await backend.bump()
        let store = makeStore(ManualClock())
        await store.attach(backend)
        await backend.goBack(to: 1, rules: [])
        await store.mirror.reloadConfiguration()
        #expect(store.rules.map(\.id) == ["new"])
        #expect(store.knownRevision == 2)
    }

    @Test("a rule made before the subscription stands appears without a poll")
    func aRuleMadeBeforeTheSubscriptionStandsAppears() async {
        let backend = FakeBackend()
        await backend.makeRuleBeforeSubscription(domainRule(.deny, "elsewhere.example.com", id: "elsewhere"))
        let store = makeStore(ManualClock())
        await store.attach(backend)
        #expect(store.rules.map(\.id) == ["elsewhere"])
        #expect(await backend.revision == store.knownRevision)
    }

    @Test("a hint that arrives while the app's own change is on the way is not lost")
    func aHintThatArrivesWhileAChangeIsOnTheWayIsNotLost() async throws {
        let backend = FakeBackend()
        let clock = ManualClock()
        let store = makeStore(clock)
        await store.attach(backend)
        // Attaching a service without settings schedules the first save. Let it happen before the case starts.
        await clock.waitForSleepers()
        clock.advance(by: 0.4)
        await until("the first settings are saved") { !store.mirror.isSending }
        await backend.holdNextApplyReply()
        try store.add(domainRule(.deny, "mine.example.com", id: "mine"))
        while await !backend.isHoldingApplyReply { try await Task.sleep(for: .milliseconds(1)) }
        // The service has our rule. Another writer adds one, and the hint overtakes the answer to our change.
        await backend.setRule(domainRule(.deny, "elsewhere.example.com", id: "elsewhere"))
        await store.mirror.handleChange(ChangeNotification(sequence: 1, kinds: [.configuration]))
        // Two sleep now: the settings save that the added rule scheduled, and the check the hint asked for.
        await clock.waitForSleepers(2)
        clock.advance(by: 0.3)
        // Real time for the check to run while the answer is still out. A slower machine can only make this case easier to pass.
        try await Task.sleep(for: .milliseconds(100))
        await backend.deliverApplyReply()
        await until("the other writer's rule appears", limit: 20) { store.rule("elsewhere") != nil }
        #expect(await backend.revision == store.knownRevision)
    }
}
