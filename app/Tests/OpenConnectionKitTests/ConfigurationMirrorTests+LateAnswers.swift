import Foundation
import PolicyCore
import Testing

@testable import OpenConnectionKit

/// The person disconnects while the service still works on a question. Its answer belongs to a connection that is gone, and what is on screen by then
/// is the app's own file again.
extension ConfigurationMirrorTests {
    private func storeWithOwnRule() throws -> RuleStore {
        let store = makeStore()
        try store.add(domainRule(.deny, "mine.example.com", id: "mine"))
        return store
    }

    @Test("rules that arrive after the disconnect do not replace the local ones")
    func rulesAfterTheDisconnectAreDropped() async throws {
        let backend = FakeBackend(rules: [domainRule(.allow, "service.example.com", id: "theirs")])
        let store = try storeWithOwnRule()
        await store.attach(backend)
        #expect(store.repository.rule("mine") == nil)
        await backend.bump()
        await backend.holdNext(.snapshot)
        let reading = Task { await store.mirror.reloadConfiguration() }
        while await !backend.isHolding(.snapshot) { await Task.yield() }
        store.detach()
        await backend.deliver(.snapshot)
        await reading.value
        #expect(store.repository.rule("mine") != nil)
        #expect(store.repository.rule("theirs") == nil)
    }

    @Test("settings that arrive after the disconnect do not replace the local ones")
    func settingsAfterTheDisconnectAreDropped() async throws {
        let backend = FakeBackend()
        let store = makeStore()
        store.settings.monitor.floatOnTop = false
        await store.attach(backend)
        await store.mirror.settingsSync.pushNow()
        var theirs = AppSettings()
        theirs.monitor.floatOnTop = true
        await backend.storeSettings(try SettingsEnvelope(settings: theirs, groups: [:], rules: [:]).encoded())
        await backend.holdNext(.settingsRead)
        let reading = Task { await store.mirror.settingsSync.readIfMoved() }
        while await !backend.isHolding(.settingsRead) { await Task.yield() }
        store.detach()
        await backend.deliver(.settingsRead)
        await reading.value
        #expect(!store.settings.monitor.floatOnTop)
    }

    @Test("the answer to an edit that comes after the disconnect leaves the local mode alone")
    func editAnsweredAfterTheDisconnectLeavesTheMode() async throws {
        let backend = FakeBackend()
        let store = makeStore()
        store.repository.mode = .silentAllow
        await store.attach(backend)
        await backend.holdNext(.apply)
        store.repository.mode = .silentDeny
        while await !backend.isHolding(.apply) { await Task.yield() }
        store.detach()
        #expect(store.repository.mode == .silentAllow)
        await backend.deliver(.apply)
        await store.flushRemote()
        #expect(store.repository.mode == .silentAllow)
    }

    @Test("a read that fails because of the disconnect leaves no message behind")
    func readFailingWithTheDisconnectIsQuiet() async throws {
        let backend = FakeBackend()
        let store = makeStore()
        await store.attach(backend)
        await backend.failReads(1)
        await backend.holdNext(.snapshot)
        let reading = Task { await store.mirror.reloadConfiguration() }
        while await !backend.isHolding(.snapshot) { await Task.yield() }
        store.detach()
        await backend.deliver(.snapshot)
        await reading.value
        #expect(store.mirror.syncMessage == nil)
    }
}
