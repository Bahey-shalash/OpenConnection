import PolicyCore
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
}
