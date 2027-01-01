import AgentClient
import PolicyCore
import PolicyWire
import Testing

@testable import OpenConnectionKit

/// A profile that is switched somewhere else (the command line, the network, a Focus) brings its own answer for apps without a rule. The rules'
/// revision does not move with it.
extension ConfigurationMirrorTests {
    private var strictProfile: Profile { Profile(id: "cafe", name: "Cafe", mode: .silentDeny) }

    @Test("a profile switched elsewhere brings its mode, also when no hint about it arrives")
    func profileSwitchedElsewhereBringsItsMode() async throws {
        let backend = FakeBackend(profiles: [strictProfile])
        await backend.setPush(false)
        let store = makeStore()
        await store.attach(backend)
        #expect(store.repository.mode == .interactive)
        _ = try await backend.setActiveProfile("cafe")
        for _ in 0..<3 { await store.mirror.poll() }
        #expect(store.repository.activeProfileID == "cafe")
        #expect(store.repository.mode == .silentDeny)
        _ = try await backend.setActiveProfile(nil)
        for _ in 0..<3 { await store.mirror.poll() }
        #expect(store.repository.mode == .interactive, "and gives it back")
    }

    @Test("a profile switched elsewhere while an edit is on its way brings its mode")
    func profileSwitchedDuringAnEditBringsItsMode() async throws {
        let backend = FakeBackend(profiles: [strictProfile])
        let store = makeStore()
        await store.attach(backend)
        await backend.holdNext(.apply)
        try store.add(domainRule(.deny, "mine.example.com", id: "mine"))
        while await !backend.isHolding(.apply) { await Task.yield() }
        _ = try await backend.setActiveProfile("cafe")
        await store.mirror.handleChange(ChangeNotification(sequence: 1, kinds: [.activeProfile]))
        await backend.deliver(.apply)
        await store.flushRemote()
        await store.mirror.refreshStatus()
        #expect(store.repository.activeProfileID == "cafe")
        #expect(store.repository.mode == .silentDeny)
        #expect(store.repository.rule("mine") != nil, "the edit is there as well")
    }
}
