import PolicyCore
import PolicyWire
import PortsTestSupport
@testable import OpenConnectionKit
import Foundation
import SharedTestSupport
import Testing

/// Local saves and the service mirror together: what is written, what is sent and what never echoes.
@MainActor struct ConfigurationMirrorTests {
    /// Used by the extension files, which cannot declare stored properties.
    let scratch = ScratchFolder("mirror")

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

    @Test("every local change of settings and rules is saved and the lock follows the setting")
    func everyLocalChangeIsSavedAndTheLockFollowsTheSetting() throws {
        let saves = CountingPersistence()
        let store = makeStore(persistence: saves)
        #expect(saves.saves.isEmpty, "nothing is written until the first edit")
        store.settings.general.blockAllTraffic = true
        #expect(saves.saves.count == 1)
        #expect(saves.saves.last?.settings.general.blockAllTraffic == true)
        #expect(!store.editingLocked)
        store.settings.security.allowRuleEditing = false
        #expect(store.editingLocked)
        store.settings.security.allowRuleEditing = true
        #expect(!store.editingLocked)
        let before = saves.saves.count
        try store.add(domainRule(.allow, "a.example.com", id: "a"))
        #expect(saves.saves.count > before)
        #expect(saves.saves.last?.configuration.policy.rules.map(\.id) == ["a"])
        #expect(saves.saves.last?.ruleMetadata.keys.sorted() == ["a"])
        store.activeProfileID = nil
        let count = saves.saves.count
        store.activeProfileID = nil
        #expect(saves.saves.count == count, "setting the same active profile writes nothing")
    }

    @Test("in service mode nothing is saved locally and detaching saves the local copy back")
    func inServiceModeNothingIsSavedLocallyAndDetachSavesTheLocalCopyBack() async throws {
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
        #expect(saves.saves.count == beforeAttach, "the file is not written while the service holds the configuration")
        store.detach()
        #expect(saves.saves.count > beforeAttach, "going back writes the local copy")
        #expect(saves.saves.last?.configuration.policy.rules.map(\.id) == ["local"])
        #expect(saves.saves.last?.settings.general.blockAllTraffic == false)
    }

    @Test("changes that come from the service are not sent back")
    func changesFromTheServiceAreNotSentBack() async throws {
        let backend = FakeBackend(profiles: [Profile(id: "p", name: "Work")])
        await backend.setPush(false)
        let store = await attached(backend)
        let pushedBefore = await backend.settingsRevision
        await backend.setActiveProfileForTest("p")
        var notified: [String?] = []
        store.onActiveProfileChange = { notified.append($0) }
        await store.mirror.handleChange(try WireCoding.decoder.decode(ChangeNotification.self, from: Data(#"{"sequence":1,"kinds":["activeProfile"]}"#.utf8)))
        #expect(store.activeProfileID == "p")
        #expect(notified == ["p"], "the hook hears a service-side change too")
        let sets = await backend.profileSets
        #expect(sets == [], "a change that came from the service is not asked for again")
        await backend.setRule(domainRule(.allow, "a.example.com", id: "a"))
        await store.mirror.reloadConfiguration()
        let applied = await backend.applied
        #expect(applied.isEmpty, "a reload sends no operations")
        let pushedAfter = await backend.settingsRevision
        #expect(pushedAfter == pushedBefore, "a reload pushes no settings")
    }

    @Test("an edit while remote sets the mode at once and sends the operation")
    func editWhileRemoteSetsTheModeAtOnceAndSendsTheOperation() async throws {
        let backend = FakeBackend()
        await backend.setPush(false)
        let store = await attached(backend)
        #expect(store.mode == .interactive)
        store.mode = .silentDeny
        #expect(store.mode == .silentDeny, "the screen shows the new mode before the service answers")
        await store.flushRemote()
        let mode = await backend.configuration.policy.mode
        #expect(mode == .silentDeny)
    }

    @Test("suspending drops the queue and keeps the snapshot, and detaching goes local")
    func suspendingDropsTheQueueKeepsTheSnapshotAndDetachingGoesLocal() async throws {
        let backend = FakeBackend(rules: [domainRule(.deny, "remote.example.com", id: "remote")])
        let store = await attached(backend)
        #expect(store.mirror.pushActive)
        store.suspendRemote()
        #expect(store.mirror.serviceAway)
        #expect(store.isRemote)
        #expect(!store.mirror.pushActive)
        #expect(store.syncMessage == RuleRepository.serviceAwayMessage)
        #expect(store.rules.map(\.id) == ["remote"])
        store.detach()
        #expect(!store.mirror.serviceAway)
        #expect(!store.isRemote)
        #expect(store.syncMessage == nil)
        #expect(store.rules.isEmpty)
    }

    @Test("detaching clears what the service reported and keeps its last lists")
    func detachClearsWhatTheServiceReportedAndKeepsItsLastLists() async throws {
        let backend = FakeBackend()
        await backend.setRequirements([try Self.requirement("a")])
        let store = await attached(backend)
        #expect(store.mirror.status.activeProfileState != nil)
        #expect(store.mirror.status.networkStatus != nil)
        #expect(store.mirror.status.trafficStatus != nil)
        #expect(!store.mirror.status.codeRequirements.isEmpty)
        store.detach()
        #expect(store.mirror.status.activeProfileState == nil)
        #expect(store.mirror.status.networkStatus == nil)
        #expect(store.mirror.status.filterVerification == nil)
        #expect(store.mirror.status.trafficStatus == nil)
        #expect(store.mirror.status.subscriptions.isEmpty)
        #expect(!store.mirror.status.codeRequirements.isEmpty, "the requirements read last stay until the next read")
    }

    @Test("with push working only every sixth poll asks the service")
    func withPushWorkingOnlyEverySixthPollAsksTheService() async throws {
        let backend = FakeBackend()
        let store = await attached(backend)
        #expect(store.mirror.pushActive)
        await backend.setRule(domainRule(.allow, "a.example.com", id: "a"))
        for _ in 1...5 { await store.poll() }
        #expect(store.rule("a") == nil, "the first five polls do not read the service")
        await store.poll()
        #expect(store.rule("a") != nil, "the sixth does")
    }

    @Test("a rule the service stored is marked unapproved when it appears")
    func ruleTheServiceStoredIsMarkedUnapprovedWhenItAppears() async throws {
        let backend = FakeBackend()
        await backend.setPush(false)
        let store = await attached(backend)
        store.repository.markUnapprovedWhenSeen("later")
        await backend.setRule(domainRule(.allow, "a.example.com", id: "later"))
        await store.poll()
        #expect(store.metadata(for: "later").approved == false)
        await store.mirror.reloadConfiguration()
        #expect(store.metadata(for: "later").approved == false)
    }

    @Test("a first attach that fails stays local and says so")
    func firstAttachThatFailsStaysLocalAndSaysSo() async throws {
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
        #expect(!store.isRemote)
        #expect(store.rules.map(\.id) == ["local"])
        #expect(store.syncMessage?.hasPrefix("The rules in the background service could not be read") == true, "\(store.syncMessage ?? "no message")")
    }
}

extension FakeBackend {
    func setActiveProfileForTest(_ id: String?) {
        activeProfileID = id
        profileState = ActiveProfileState(profileID: id, source: .manual, persisted: true)
    }
}
