import PortsTestSupport
import Testing
@testable import OpenConnectionKit

extension ConfigurationMirrorTests {
    @Test("the store erases the service's history through its backend")
    func storeErasesTheServicesHistoryThroughItsBackend() async {
        let backend = FakeBackend()
        await backend.setPush(false)
        let store = makeStore()
        await store.attach(backend)
        let kept = await store.mirror.eraseHistory()
        #expect(kept?.connections == 4)
        #expect(kept?.ruleUsage == 0)
        let everything = await store.mirror.eraseHistory(includeRuleUsage: true)
        #expect(everything?.ruleUsage == 2)
        let asked = await backend.erases
        #expect(asked == [false, true])
        #expect(store.syncMessage == nil)
        await backend.refuseErase("unauthorized")
        let refused = await store.mirror.eraseHistory()
        #expect(refused == nil)
        #expect(store.syncMessage != nil, "a refusal is shown, not swallowed")
        let local = makeStore()
        let none = await local.mirror.eraseHistory()
        #expect(none == nil, "without a service there is nothing to erase")
    }

    @Test("the notice of a store that cannot be read goes with the erase that started it afresh")
    func theNoticeOfAStoreThatCannotBeReadGoesWithTheErase() async {
        let backend = FakeBackend()
        await backend.setPush(false)
        await backend.setStatistics(.unavailable)
        let store = makeStore()
        await store.attach(backend)
        await store.mirror.refreshStatus()
        #expect(store.mirror.status.trafficStatus?.state == .unavailable)
        await store.mirror.eraseHistory()
        #expect(store.mirror.status.trafficStatus?.state == .ok)
    }
}
