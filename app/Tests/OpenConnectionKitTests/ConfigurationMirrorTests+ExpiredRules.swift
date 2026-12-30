import Foundation
import PolicyCore
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// Temporary rules that ran out are offered again with one click, so the offer must come from where no other program can write (invariants.md F28).
extension ConfigurationMirrorTests {
    private struct PlantedRules: ConfigurationPersisting {
        let rules: [Rule]
        func load() throws -> PersistedState? {
            let configuration = Configuration(policy: Policy(rules: rules))
            return PersistedState(configuration: configuration, ruleMetadata: [:], groupMetadata: [:], activeProfileID: nil, settings: AppSettings())
        }
        func save(_ state: PersistedState) throws {}
    }
    private func temporary(_ id: String, _ domain: String = "example.com", until deadline: Date) -> Rule {
        var rule = domainRule(.allow, domain, id: id)
        rule.lifetime = Lifetime(.untilDate, deadline: deadline)
        return rule
    }
    /// A store on `backend` that has sent what it had to send.
    private func connected(_ backend: FakeBackend, _ clock: ManualClock) async -> RuleStore {
        let store = makeStore(clock)
        await store.attach(backend)
        await store.pushSettingsNow()
        return store
    }

    @Test("the next start of the app has the expired rules from the service, and a dismissed one stays away")
    func theNextStartHasTheExpiredRules() async throws {
        let (backend, clock) = (FakeBackend(), ManualClock())
        await backend.setPush(false)
        let store = await connected(backend, clock)
        for id in ["one", "two"] { try store.add(temporary(id, until: clock.now().addingTimeInterval(5))) }
        clock.advance(by: 6)
        #expect(try store.removeExpiredRules() == 2)
        await store.flushRemote()
        await store.pushSettingsNow()
        let next = await connected(backend, clock)
        #expect(next.expiredTemporary.map(\.id) == ["one", "two"])
        next.repository.dismissExpired("one")
        #expect(next.mirror.isSending, "the dismissal is on its way")
        await next.pushSettingsNow()
        #expect(await connected(backend, clock).expiredTemporary.map(\.id) == ["two"])
    }

    @Test("a rule that ran out in the local file is not offered once the service is there", arguments: [true, false])
    func aRuleOfTheLocalFileIsNotOffered(serviceHoldsSettings: Bool) async throws {
        let (backend, clock) = (FakeBackend(), ManualClock())
        await backend.setPush(false)
        if serviceHoldsSettings { await backend.holdSettings(try SettingsEnvelope(settings: AppSettings(), groups: [:], rules: [:]).encoded()) }
        let planted = temporary("planted", "evil.example", until: clock.now().addingTimeInterval(-60))
        let store = makeStore(clock, persistence: PlantedRules(rules: [planted]))
        #expect(try store.removeExpiredRules() == 1)
        #expect(store.expiredTemporary.map(\.id) == ["planted"], "without the service there is only the file")
        await store.attach(backend)
        #expect(store.expiredTemporary.isEmpty)
        await store.pushSettingsNow()
        #expect(try SettingsEnvelope.decode(await backend.settingsData).expiredRules == nil)
    }

    @Test("long expired rules never make the settings too large to save, and the latest are kept")
    func theStoredExpiredRulesAreBounded() throws {
        let clock = ManualClock()
        #expect(SettingsEnvelope.latest([]) == nil)
        let rules = (0..<200).map { index in
            var rule = temporary("r\(index)", until: clock.now())
            rule.notes = String(repeating: "x", count: 1000)
            return rule
        }
        let kept = try #require(SettingsEnvelope.latest(rules))
        #expect(kept == Array(rules.suffix(kept.count)))
        #expect((20..<33).contains(kept.count))
        #expect(try JSONEncoder().encode(kept).count <= 33 * 1024)
    }
}
