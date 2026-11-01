import PolicyCore
import PolicyWire
import PortsTestSupport
import XCTest
@testable import OpenConnectionKit

/// Local saves and the service mirror together: what is written, what is sent and what never echoes. Pinned before the store was split.
@MainActor final class ConfigurationMirrorBehaviourTests: XCTestCase {
    /// Counts saves and keeps the last one.
    private final class CountingPersistence: ConfigurationPersisting, @unchecked Sendable {
        private let lock = NSLock()
        private var saved: [PersistedState] = []
        var saves: [PersistedState] { lock.withLock { saved } }
        func load() throws -> PersistedState? { nil }
        func save(_ state: PersistedState) throws { lock.withLock { saved.append(state) } }
    }
    private func attached(_ backend: FakeBackend, persistence: any ConfigurationPersisting = InMemoryPersistence()) async -> RuleStore {
        let store = makeStore(ManualClock(), persistence: persistence)
        await store.attach(backend)
        return store
    }

    private static func requirement(_ key: String) throws -> CodeRequirementRecord {
        try FakeBackend.decode([
            "key": key, "path": "/usr/bin/\(key)", "requirement": "anchor apple", "signatureKind": "developer", "createdAt": "2026-10-01T00:00:00Z",
            "updatedAt": "2026-10-01T00:00:00Z", "acceptedModifications": 0
        ])
    }

    func testEveryLocalChangeOfSettingsAndRulesIsSavedAndTheLockFollowsTheSetting() throws {
        let saves = CountingPersistence()
        let store = makeStore(persistence: saves)
        XCTAssertTrue(saves.saves.isEmpty, "nothing is written until the first edit")
        store.settings.general.blockAllTraffic = true
        XCTAssertEqual(saves.saves.count, 1)
        XCTAssertEqual(saves.saves.last?.settings.general.blockAllTraffic, true)
        XCTAssertFalse(store.editingLocked)
        store.settings.security.allowRuleEditing = false
        XCTAssertTrue(store.editingLocked)
        store.settings.security.allowRuleEditing = true
        XCTAssertFalse(store.editingLocked)
        let before = saves.saves.count
        try store.add(domainRule(.allow, "a.example.com", id: "a"))
        XCTAssertGreaterThan(saves.saves.count, before)
        XCTAssertEqual(saves.saves.last?.configuration.policy.rules.map(\.id), ["a"])
        XCTAssertEqual(saves.saves.last?.ruleMetadata.keys.sorted(), ["a"])
        store.activeProfileID = nil
        let count = saves.saves.count
        store.activeProfileID = nil
        XCTAssertEqual(saves.saves.count, count, "setting the same active profile writes nothing")
    }

    func testInServiceModeNothingIsSavedLocallyAndDetachSavesTheLocalCopyBack() async throws {
        let saves = CountingPersistence()
        let backend = FakeBackend(rules: [domainRule(.deny, "remote.example.com", id: "remote")])
        await backend.setPush(false)
        let store = makeStore(persistence: saves)
        try store.add(domainRule(.allow, "local.example.com", id: "local"))
        let beforeAttach = saves.saves.count
        await store.attach(backend)
        store.settings.general.blockAllTraffic = true
        try store.add(domainRule(.deny, "b.example.com", id: "b"))
        await store.flushRemote()
        await store.pushSettingsNow()
        XCTAssertEqual(saves.saves.count, beforeAttach, "the file is not written while the service holds the configuration")
        store.detach()
        XCTAssertGreaterThan(saves.saves.count, beforeAttach, "going back writes the local copy")
        XCTAssertEqual(saves.saves.last?.configuration.policy.rules.map(\.id), ["local"])
        XCTAssertEqual(saves.saves.last?.settings.general.blockAllTraffic, false)
    }

    func testChangesFromTheServiceAreNotSentBack() async throws {
        let backend = FakeBackend(profiles: [Profile(id: "p", name: "Work")])
        await backend.setPush(false)
        let store = await attached(backend)
        let pushedBefore = await backend.settingsRevision
        await backend.setActiveProfileForTest("p")
        var notified: [String?] = []
        store.onActiveProfileChange = { notified.append($0) }
        await store.mirror.handleChange(try WireCoding.decoder.decode(ChangeNotification.self, from: Data(#"{"sequence":1,"kinds":["activeProfile"]}"#.utf8)))
        XCTAssertEqual(store.activeProfileID, "p")
        XCTAssertEqual(notified, ["p"], "the hook hears a service-side change too")
        let sets = await backend.profileSets
        XCTAssertEqual(sets, [], "a change that came from the service is not asked for again")
        await backend.setRule(domainRule(.allow, "a.example.com", id: "a"))
        await store.mirror.reloadConfiguration()
        let applied = await backend.applied
        XCTAssertTrue(applied.isEmpty, "a reload sends no operations")
        let pushedAfter = await backend.settingsRevision
        XCTAssertEqual(pushedAfter, pushedBefore, "a reload pushes no settings")
    }

    func testAnEditWhileRemoteSetsTheEffectiveModeAtOnceAndSendsTheOperation() async throws {
        let backend = FakeBackend()
        await backend.setPush(false)
        let store = await attached(backend)
        XCTAssertEqual(store.mode, .interactive)
        store.mode = .silentDeny
        XCTAssertEqual(store.mode, .silentDeny, "the screen shows the new mode before the service answers")
        await store.flushRemote()
        let mode = await backend.configuration.policy.mode
        XCTAssertEqual(mode, .silentDeny)
    }

    func testSuspendingDropsTheQueueKeepsTheSnapshotAndAttachFailingWhileAwayGoesLocal() async throws {
        let backend = FakeBackend(rules: [domainRule(.deny, "remote.example.com", id: "remote")])
        let store = await attached(backend)
        XCTAssertTrue(store.mirror.pushActive)
        store.suspendRemote()
        XCTAssertTrue(store.mirror.serviceAway)
        XCTAssertTrue(store.isRemote)
        XCTAssertFalse(store.mirror.pushActive)
        XCTAssertEqual(store.syncMessage, RuleRepository.serviceAwayMessage)
        XCTAssertEqual(store.rules.map(\.id), ["remote"])
        store.detach()
        XCTAssertFalse(store.mirror.serviceAway)
        XCTAssertFalse(store.isRemote)
        XCTAssertNil(store.syncMessage)
        XCTAssertTrue(store.rules.isEmpty)
    }

    func testDetachClearsWhatTheServiceReportedAndKeepsItsLastLists() async throws {
        let backend = FakeBackend()
        await backend.setRequirements([try Self.requirement("a")])
        let store = await attached(backend)
        XCTAssertNotNil(store.mirror.status.activeProfileState)
        XCTAssertNotNil(store.mirror.status.networkStatus)
        XCTAssertNotNil(store.mirror.status.trafficStatus)
        XCTAssertFalse(store.mirror.status.codeRequirements.isEmpty)
        store.detach()
        XCTAssertNil(store.mirror.status.activeProfileState)
        XCTAssertNil(store.mirror.status.networkStatus)
        XCTAssertNil(store.mirror.status.filterVerification)
        XCTAssertNil(store.mirror.status.trafficStatus)
        XCTAssertTrue(store.mirror.status.subscriptions.isEmpty)
        XCTAssertFalse(store.mirror.status.codeRequirements.isEmpty, "the requirements read last stay until the next read")
    }

    func testWithPushWorkingOnlyEverySixthPollAsksTheService() async throws {
        let backend = FakeBackend()
        let store = await attached(backend)
        XCTAssertTrue(store.mirror.pushActive)
        await backend.setRule(domainRule(.allow, "a.example.com", id: "a"))
        for _ in 1...5 { await store.poll() }
        XCTAssertNil(store.rule("a"), "the first five polls do not read the service")
        await store.poll()
        XCTAssertNotNil(store.rule("a"), "the sixth does")
    }

    func testARuleTheServiceStoredIsMarkedUnapprovedWhenItAppears() async throws {
        let backend = FakeBackend()
        await backend.setPush(false)
        let store = await attached(backend)
        store.repository.markUnapprovedWhenSeen("later")
        await backend.setRule(domainRule(.allow, "a.example.com", id: "later"))
        await store.poll()
        XCTAssertEqual(store.metadata(for: "later").approved, false)
        await store.mirror.reloadConfiguration()
        XCTAssertEqual(store.metadata(for: "later").approved, false)
    }

    func testAFirstAttachThatFailsStaysLocalAndSaysSo() async throws {
        struct Failing: ConfigurationBackend {
            func revisions() async throws -> ConfigurationRevisions { throw StoreError.invalid("x") }
            func snapshot(includeBlocklistRules: Bool) async throws -> ConfigurationSnapshot { throw StoreError.invalid("gone") }
            func apply(_ change: ConfigurationChange) async throws -> ConfigurationChangeResult { throw StoreError.invalid("x") }
            func settingsSnapshot() async throws -> SettingsSnapshot { throw StoreError.invalid("x") }
            func pushSettings(_ change: SettingsChange) async throws -> ConfigurationRevisions { throw StoreError.invalid("x") }
            func ruleUsage() async throws -> [RuleUsageEntry] { [] }
        }
        let store = makeStore()
        try store.add(domainRule(.allow, "local.example.com", id: "local"))
        await store.attach(Failing())
        XCTAssertFalse(store.isRemote)
        XCTAssertEqual(store.rules.map(\.id), ["local"])
        XCTAssertTrue(store.syncMessage?.hasPrefix("Could not read the service configuration") == true, store.syncMessage ?? "no message")
    }
}

extension FakeBackend {
    func setActiveProfileForTest(_ id: String?) {
        activeProfileID = id
        profileState = ActiveProfileState(profileID: id, source: .manual, persisted: true)
    }
}
