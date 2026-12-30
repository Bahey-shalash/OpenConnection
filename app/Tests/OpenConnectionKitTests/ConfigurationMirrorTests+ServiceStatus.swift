import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import OpenConnectionKit

/// What the mirror learns from the service beyond the rules: its status, the pushed hints, polling and the active profile.
extension ConfigurationMirrorTests {
    private func attached(_ backend: FakeBackend, push: Bool = true) async -> RuleStore {
        await backend.setPush(push)
        let store = makeStore()
        await store.attach(backend)
        return store
    }

    @Test("attaching reads the status and subscribes to push")
    func attachingReadsTheStatusAndSubscribesToPush() async throws {
        let backend = FakeBackend()
        await backend.setNetwork(
            NetworkStatus(
                snapshot: try FakeBackend.decode([
                    "satisfied": true, "interfaceKind": "wifi", "ssid": "HomeNet", "gateway": "192.0.2.1", "observedAt": "2027-01-15T08:00:00Z"
                ]), matchedProfileID: nil, outcome: .noMatch))
        await backend.setVerification(try FakeBackend.decode(["enabled": true, "reportsChecked": 40, "mismatchCount": 2, "recent": []]))
        let store = await attached(backend)
        #expect(store.mirror.pushActive)
        let calls = await backend.subscribeCalls
        #expect(calls == 1)
        #expect(store.mirror.status.networkStatus?.snapshot?.ssid == "HomeNet")
        #expect(store.mirror.status.networkStatus?.outcome == .noMatch)
        #expect(store.mirror.status.filterVerification?.mismatchCount == 2)
        #expect(store.mirror.status.trafficStatus?.state == .ok)
        let without = await attached(FakeBackend(), push: false)
        #expect(!without.mirror.pushActive, "an unavailable push falls back to polling")
    }

    @Test("files the service restored after damage are told once attached, and forgotten when the service is gone")
    func restoredFilesAreTold() async throws {
        let backend = FakeBackend()
        await backend.setRepairs(StorageRepairs(rules: true, settings: false, emptiedLists: ["ads"]))
        let store = await attached(backend, push: false)
        func notice(_ store: RuleStore) -> String? { store.mirror.status.repairNotice { $0 == "ads" ? "Ads and Trackers" : $0 } }
        let told = try #require(notice(store))
        #expect(told.contains("rules were damaged") && told.contains("import them again: Ads and Trackers.") && !told.contains("settings were"))
        // The list has rules again: the service no longer names it, and the notice goes without a new connection.
        await backend.setRepairs(StorageRepairs(rules: true, settings: false, emptiedLists: []))
        await store.mirror.poll()
        #expect(notice(store)?.contains("Ads") == false)
        store.mirror.status.clearLive()
        #expect(notice(store) == nil)
        #expect(await notice(attached(FakeBackend())) == nil)
    }

    @Test("what a service that kept crashing left out is told as that, not as damage")
    func whatACrashingServiceLeftOutIsTold() async throws {
        let backend = FakeBackend()
        await backend.setRepairs(StorageRepairs(rules: true, settings: true, emptiedLists: [], afterCrashes: true, pausedLists: ["ads"]))
        let store = await attached(backend, push: false)
        func notice() -> String? { store.mirror.status.repairNotice { $0 == "ads" ? "Ads and Trackers" : $0 } }
        #expect(
            notice() == """
                The background service stopped several times in a row. The rules from before the last change are in force. Check your latest rules. \
                The settings from before the last change are in force. Check your settings. \
                These blocklists are off until you update them or restart the Mac: Ads and Trackers.
                """)
        await backend.setRepairs(StorageRepairs(rules: false, settings: false, emptiedLists: [], serviceFile: true))
        await store.mirror.poll()
        #expect(notice() == "The background service could not use its own setup file, so an earlier copy of it is in force.")
    }

    @Test("a pushed hint refreshes only what changed")
    func pushedHintRefreshesOnlyWhatChanged() async throws {
        let backend = FakeBackend()
        let store = await attached(backend)
        await backend.setRule(domainRule(.deny, "pushed.example.com", id: "pushed"))
        await store.mirror.handleChange(
            try WireCoding.decoder.decode(ChangeNotification.self, from: Data("{\"sequence\":1,\"kinds\":[\"configuration\"]}".utf8)))
        #expect(store.rules.map(\.id) == ["pushed"])
        await backend.setVerification(try FakeBackend.decode(["enabled": true, "reportsChecked": 5, "mismatchCount": 1, "recent": []]))
        await store.mirror.handleChange(
            try WireCoding.decoder.decode(ChangeNotification.self, from: Data("{\"sequence\":2,\"kinds\":[\"filterVerification\"]}".utf8)))
        #expect(store.mirror.status.filterVerification?.mismatchCount == 1)
        var prompts = 0
        store.onPromptsChanged = { prompts += 1 }
        await store.mirror.handleChange(try WireCoding.decoder.decode(ChangeNotification.self, from: Data("{\"sequence\":3,\"kinds\":[\"prompts\"]}".utf8)))
        #expect(prompts == 1)
        // A missing sequence number means a hint was lost, so everything is re-read.
        await backend.setRule(domainRule(.deny, "second.example.com", id: "second"))
        await store.mirror.handleChange(try WireCoding.decoder.decode(ChangeNotification.self, from: Data("{\"sequence\":9,\"kinds\":[\"network\"]}".utf8)))
        #expect(Set(store.rules.map(\.id)) == ["pushed", "second"])
    }

    /// Pins invariants.md X30: with push active the poll is only a safety net, and reads the service every sixth time.
    @Test("with push active polling is a safety net that reads on the sixth poll")
    func withPushActivePollingIsASafetyNetThatReadsOnTheSixthPoll() async throws {
        let backend = FakeBackend()
        let store = await attached(backend)
        await backend.setRule(domainRule(.deny, "late.example.com", id: "late"))
        for _ in 0..<5 { await store.poll() }
        #expect(store.rules.isEmpty, "with push active, five polls in a row do nothing")
        await store.poll()
        #expect(store.rules.map(\.id) == ["late"], "the sixth poll reads the service")
        let poller = await attached(FakeBackend(), push: false)
        #expect(!poller.mirror.pushActive)
    }

    @Test("the active profile goes through the service and a refusal reverts it")
    func activeProfileGoesThroughTheServiceAndARefusalRevertsIt() async throws {
        let backend = FakeBackend()
        let store = await attached(backend)
        let c = ProfileController(store: store)
        let p = try c.create(name: "Café", mode: .silentDeny)
        await store.flushRemote()
        var seen: [String?] = []
        store.onActiveProfileChange = { seen.append($0) }
        try c.activate(p.id)
        await store.flushRemote()
        let sets = await backend.profileSets
        #expect(sets == [p.id])
        #expect(store.mirror.status.activeProfileState?.source == .manual)
        #expect(store.mode == .silentDeny)
        #expect(seen == [p.id])
        await backend.setRefuse(.unauthorized)
        try c.activate(nil)
        await store.flushRemote()
        #expect(store.activeProfileID == p.id, "the service refused, so the old profile stays")
        #expect(store.syncMessage?.contains("refused") == true, "\(store.syncMessage ?? "")")
        #expect(seen.last == p.id)
    }

    @Test("an active profile change that is pushed updates the store and tells the DNS side")
    func activeProfileChangeThatIsPushedUpdatesTheStoreAndTellsTheDNSSide() async throws {
        let backend = FakeBackend()
        let store = await attached(backend)
        _ = try ProfileController(store: store).create(name: "Work")
        await store.flushRemote()
        let id = try #require(store.profiles.first?.id)
        var seen: [String?] = []
        store.onActiveProfileChange = { seen.append($0) }
        await backend.setActiveProfileFromOutside(id)
        await store.mirror.handleChange(
            try WireCoding.decoder.decode(ChangeNotification.self, from: Data("{\"sequence\":1,\"kinds\":[\"activeProfile\"]}".utf8)))
        #expect(store.activeProfileID == id)
        #expect(seen == [id])
        let sets = await backend.profileSets
        #expect(sets.isEmpty, "a pushed change is not sent back")
    }

    @Test("how often rules were used is asked for only while a window can show it, and at once when one opens")
    func usageIsAskedForOnlyWhileAWindowCanShowIt() async throws {
        let backend = FakeBackend()
        await backend.setRule(domainRule(.deny, "used.example.com", id: "used"))
        let store = await attached(backend, push: false)
        store.mirror.showsUsage = { false }
        await backend.setUsage([RuleUsageEntry(ruleID: "used", lastMatch: 1_800_000_000, matchCount: 7)])
        // The usage is read in one of three polls.
        for _ in 0..<3 { await store.mirror.poll() }
        #expect(store.repository.ruleMetadata["used"]?.useCount != 7)
        await store.mirror.readUsage()
        #expect(store.repository.ruleMetadata["used"]?.useCount == 7)
    }
}
