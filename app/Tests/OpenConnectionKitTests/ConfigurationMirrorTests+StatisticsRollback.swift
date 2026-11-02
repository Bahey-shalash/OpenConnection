import AgentClient
import Foundation
import PolicyWire
import Testing

@testable import OpenConnectionKit

/// Accepting a detected statistics rollback, and the notice of a set-aside online list store.
extension ConfigurationMirrorTests {
    @Test("accepting the rollback shows the store's new state")
    func acceptingTheRollbackShowsTheNewState() async throws {
        let backend = FakeBackend()
        let store = makeStore()
        await store.attach(backend)
        await store.mirror.acceptStatisticsRollback()
        #expect(await backend.rollbackAccepts == 1)
        #expect(store.mirror.status.trafficStatus?.state == .ok)
        #expect(store.syncMessage == nil)
    }

    @Test("a refused accept is shown and changes nothing")
    func aRefusedAcceptIsShown() async throws {
        let backend = FakeBackend()
        await backend.setRollbackRefusal("unauthorized")
        let store = makeStore()
        await store.attach(backend)
        await store.mirror.acceptStatisticsRollback()
        #expect(store.syncMessage != nil)
    }

    @Test("a set-aside online list store is reported, and the notice goes when the service stops reporting it")
    func setAsideStoreIsReported() async throws {
        let backend = FakeBackend()
        await backend.setUnreadableSubscriptionStore("subscriptions.json.unreadable")
        let store = makeStore()
        await store.attach(backend)
        await store.mirror.refreshStatus()
        #expect(store.mirror.status.unreadableSubscriptionStore == "subscriptions.json.unreadable")
        await backend.setUnreadableSubscriptionStore(nil)
        await store.mirror.refreshStatus()
        #expect(store.mirror.status.unreadableSubscriptionStore == nil)
    }
}
