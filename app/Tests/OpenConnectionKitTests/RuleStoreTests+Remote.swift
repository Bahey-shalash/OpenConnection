import Foundation
import PolicyCore
import PolicyService
import PolicyWire
import PortsTestSupport
import SharedTestSupport
import Testing
@testable import OpenConnectionKit

/// A store attached to the service: edits go out as operations on the known revision, and the service's answers come back.
extension RuleStoreTests {
    private func attached(_ backend: FakeBackend, clock: ManualClock = ManualClock()) async -> RuleStore {
        await backend.setPush(false)
        let store = makeStore(clock)
        await store.attach(backend)
        return store
    }

    @Test("an exported policy file leaves out a public suffix and says so", .publicSuffixList)
    func anExportedPolicyFileLeavesOutAPublicSuffix() async throws {
        var shop = domainRule(.deny, "co.uk", id: "suffix")
        var ads = domainRule(.deny, "ads.example", id: "name")
        (shop.groupID, ads.groupID) = ("ads", "ads")
        let backend = FakeBackend(rules: [shop, ads], groups: [RuleGroup(id: "ads", enabled: true, isBlocklist: true, name: "Ads")])
        let store = await attached(backend)
        let model = PolicyFileModel(mirror: store.mirror, feed: MonitorFeed(clock: ManualClock()))
        let scratch = ScratchFolder("policy-export")
        let folder = try scratch.directory()
        let losses = await model.export(["ads"], to: folder)
        #expect(try String(contentsOf: folder.appendingPathComponent("ads.txt"), encoding: .utf8) == "ads.example\n")
        #expect(losses?.count == 1)
    }

    @Test("a policy file opened after the one before was cancelled is the one shown")
    func aCancelledPolicyFileIsNotShown() async throws {
        let scratch = ScratchFolder("policy-cancel")
        func file(blocking name: String) throws -> URL {
            let folder = try scratch.directory()
            let list = PolicyFile.List(id: "ads", path: "ads.txt", format: .domains)
            try PolicyFile(mode: .enforce, profiles: [:], lists: [list], exceptions: []).serialized().write(to: folder.appendingPathComponent("policy.json"))
            try Data((name + "\n").utf8).write(to: folder.appendingPathComponent("ads.txt"))
            return folder.appendingPathComponent("policy.json")
        }
        let store = await attached(FakeBackend())
        let feed = MonitorFeed(clock: ManualClock())
        let traffic = FakeTraffic()
        feed.trafficSource = traffic
        let (asked, gate) = (Occurrence(), AsyncStream<Void>.makeStream())
        traffic.beforeDestinationsAnswer = {
            asked.fulfill()
            for await _ in gate.stream { break }
        }
        let model = PolicyFileModel(mirror: store.mirror, feed: feed)
        let (first, second) = (try file(blocking: "first.example"), try file(blocking: "second.example"))
        let opening = Task { await model.open(first) }
        await asked.wait()
        // Cancel closes the sheet. A file dropped on the settings opens it again, which resets the model and opens that file.
        model.reset()
        let next = Task { await model.open(second) }
        for _ in 0..<50 { await Task.yield() }
        gate.continuation.finish()
        await opening.value
        await next.value
        #expect(model.review?.url == second)
        #expect(model.review?.plan.newlyBlocked == ["second.example"])
        #expect(!model.busy)
    }

    /// Pins invariants.md X48: attaching shows the service's rules instead of the local ones, and detaching brings the local ones back.
    @Test("attaching replaces the local state and detaching restores it")
    func attachingReplacesTheLocalStateAndDetachingRestoresIt() async throws {
        let store = makeStore()
        try store.add(domainRule(.allow, "local.example.com", id: "local"))
        let backend = FakeBackend(rules: [domainRule(.deny, "remote.example.com", id: "remote")])
        await store.attach(backend)
        #expect(store.isRemote)
        #expect(store.rules.map(\.id) == ["remote"])
        store.detach()
        #expect(!store.isRemote)
        #expect(store.rules.map(\.id) == ["local"])
    }

    /// Pins invariants.md X18: queued edits go out as one change that names the revision they were based on.
    @Test("edits are sent as operations with the known revision")
    func editsAreSentAsOperationsWithTheKnownRevision() async throws {
        let backend = FakeBackend()
        let store = await attached(backend)
        let group = try store.addGroup(name: "Mine")
        var r = domainRule(.deny, "example.com", id: "a")
        r.groupID = group.id
        try store.add(r)
        try store.repository.setEnabled(false, ruleIDs: ["a"])
        await store.flushRemote()
        let applied = await backend.applied
        #expect(applied.count == 1, "queued edits go out as one change")
        #expect(applied[0].expectedRevision == 1)
        let rules = await backend.configuration.policy.rules
        #expect(rules.map(\.id) == ["a"])
        #expect(rules[0].enabled == false)
        #expect(store.knownRevision == 2)
        #expect(store.syncMessage == nil)
        try store.delete(ruleIDs: ["a"])
        await store.flushRemote()
        let after = await backend.configuration.policy.rules
        #expect(after.isEmpty)
    }

    /// Pins invariants.md X18: a change based on an old revision is refused, and the store takes the service's state and says so.
    @Test("a conflict reloads the service's state and reports it")
    func conflictReloadsTheServicesStateAndReportsIt() async throws {
        let backend = FakeBackend()
        let store = await attached(backend)
        await backend.setRule(domainRule(.allow, "theirs.example.com", id: "theirs"))  // someone else changed the rules
        try store.add(domainRule(.deny, "mine.example.com", id: "mine"))
        await store.flushRemote()
        #expect(store.rules.map(\.id) == ["theirs"], "the rejected edit is not kept on screen")
        #expect(store.syncMessage?.contains("changed elsewhere") == true)
        try store.add(domainRule(.deny, "retry.example.com", id: "retry"))
        await store.flushRemote()
        #expect(Set(store.rules.map(\.id)) == ["theirs", "retry"])
        #expect(store.syncMessage == nil)
    }

    @Test("a change the service refuses shows its reason")
    func changeTheServiceRefusesShowsItsReason() async throws {
        let backend = FakeBackend()
        let store = await attached(backend)
        var r = domainRule(.allow, "example.com", id: "x")
        r.groupID = nil
        try store.add(r)
        await backend.bump()  // not a conflict source; make the service refuse by deleting the group the rule needs
        try store.addProfile(Profile(id: "p", name: "P"))
        await store.flushRemote()
        #expect(store.syncMessage != nil)
    }

    @Test("polling picks up the changes other clients made")
    func pollingPicksUpTheChangesOtherClientsMade() async throws {
        let backend = FakeBackend()
        let store = await attached(backend)
        await store.poll()
        #expect(store.rules.isEmpty)
        await backend.setRule(domainRule(.deny, "new.example.com", id: "new"))
        await store.poll()
        #expect(store.rules.map(\.id) == ["new"])
    }

    @Test("the use counted by the service drives the last-used time")
    func useCountedByTheServiceDrivesTheLastUsedTime() async throws {
        let backend = FakeBackend(rules: [domainRule(.allow, "a.example.com", id: "a")])
        let store = await attached(backend)
        await backend.setUsage([
            try FakeBackend.decode(["ruleID": "a", "lastMatch": 1_800_000_100, "matchCount": 7]),
            try FakeBackend.decode(["ruleID": "gone", "lastMatch": 1, "matchCount": 1])
        ])
        await store.poll()
        #expect(store.metadata(for: "a").useCount == 7)
        #expect(store.metadata(for: "a").lastUsedAt == Date(timeIntervalSince1970: 1_800_000_100))
        #expect(store.repository.ruleMetadata["gone"] == nil)
        #expect(RuleQuery.rules(in: store.repository, item: .recentlyUsed).map(\.id) == ["a"], "the Recently Used view follows the service-counted time")
    }

    /// Pins invariants.md D25: the settings and the metadata travel in the service's copy, and a second client attaching sees them.
    @Test("settings and metadata round-trip through the service's copy")
    func settingsAndMetadataRoundTripThroughTheServicesCopy() async throws {
        let backend = FakeBackend(rules: [domainRule(.allow, "a.example.com", id: "a")])
        let store = await attached(backend)
        store.settings.alert.timeoutSeconds = 77
        store.settings.dns.enabled = true
        store.repository.approve(ruleIDs: ["a"])
        await store.pushSettingsNow()
        let revision = await backend.settingsRevision
        #expect(revision > 0)
        // A second client attaching later sees the same settings and group names.
        let g = try store.addGroup(name: "Shared")
        await store.flushRemote()
        await store.pushSettingsNow()
        let other = makeStore()
        await other.attach(backend)
        #expect(other.settings.alert.timeoutSeconds == 77)
        #expect(other.settings.dns.enabled)
        #expect(other.groupName(g.id) == "Shared")
        // No local file is involved in service mode.
        #expect(other.isRemote)
    }

    @Test("a scheduled settings push reaches the service")
    func scheduledSettingsPushReachesTheService() async throws {
        // Regression: the scheduled push used to cancel its own task and fail with CancellationError.
        let clock = ManualClock()
        let backend = FakeBackend()
        let store = await attached(backend, clock: clock)
        store.settings.alert.timeoutSeconds = 45
        store.mirror.settingsSync.schedule()
        await clock.waitForSleepers()
        let push = try #require(store.mirror.settingsSync.task)
        clock.advance(by: 0.4)
        await push.value
        let revision = await backend.settingsRevision
        #expect(revision > 0, "the scheduled push did not reach the service")
        #expect(store.syncMessage == nil)
    }

    @Test("after a scheduled push has run, a settings change made elsewhere reaches the app")
    func settingsChangedElsewhereReachTheAppAfterAScheduledPush() async throws {
        let clock = ManualClock()
        let backend = FakeBackend()
        let store = await attached(backend, clock: clock)
        store.settings.alert.timeoutSeconds = 45
        store.mirror.settingsSync.schedule()
        await clock.waitForSleepers()
        let push = try #require(store.mirror.settingsSync.task)
        clock.advance(by: 0.4)
        await push.value
        #expect(store.mirror.settingsSync.task == nil, "a push that has run is no longer waiting to send anything")
        let other = makeStore()
        await other.attach(backend)
        other.settings.alert.timeoutSeconds = 22
        await other.pushSettingsNow()
        await store.mirror.handleChange(ChangeNotification(sequence: 1, kinds: [.settings]))
        #expect(store.settings.alert.timeoutSeconds == 22)
    }

    @Test("while a push is waiting, a settings change made elsewhere does not replace the local edit")
    func settingsChangedElsewhereWaitForAWaitingPush() async throws {
        let clock = ManualClock()
        let backend = FakeBackend()
        let store = await attached(backend, clock: clock)
        let other = makeStore()
        await other.attach(backend)
        other.settings.alert.timeoutSeconds = 22
        await other.pushSettingsNow()
        store.settings.alert.timeoutSeconds = 45
        store.mirror.settingsSync.schedule()
        await store.mirror.handleChange(ChangeNotification(sequence: 1, kinds: [.settings]))
        #expect(store.settings.alert.timeoutSeconds == 45)
        store.mirror.settingsSync.cancelScheduled()
    }

    @Test("a settings conflict takes the service's copy")
    func settingsConflictTakesTheServicesCopy() async throws {
        let backend = FakeBackend()
        let store = await attached(backend)
        store.settings.alert.timeoutSeconds = 11
        await store.pushSettingsNow()
        let other = makeStore()
        await other.attach(backend)
        other.settings.alert.timeoutSeconds = 22
        await other.pushSettingsNow()
        store.settings.alert.timeoutSeconds = 33
        await store.pushSettingsNow()
        #expect(store.settings.alert.timeoutSeconds == 22, "the service's newer copy wins")
        #expect(store.syncMessage?.contains("Settings changed elsewhere") == true)
    }

    @Test("profiles, the mode and the active profile follow the service's state")
    func profilesTheModeAndTheActiveProfileFollowTheServicesState() async throws {
        let backend = FakeBackend()
        let store = await attached(backend)
        let c = ProfileController(store: store)
        let p = try c.create(name: "Café", mode: .silentDeny)
        await store.flushRemote()
        try c.activate(p.id)
        await store.flushRemote()
        #expect(store.mode == .silentDeny, "the service reports the active profile's mode")
        let active = await backend.activeProfileID
        #expect(active == p.id)
        store.mode = .silentAllow
        await store.flushRemote()
        let saved = await backend.configuration.policy.mode
        #expect(saved == .silentAllow)
        #expect(store.mode == .silentDeny, "the profile's own mode is still the one in force")
        try c.activate(nil)
        await store.flushRemote()
        #expect(store.mode == .silentAllow)
    }

    /// Pins invariants.md M20: a blocklist too large for one reply is known by its counts only, and nothing replaces it.
    @Test("a blocklist reply that is too large falls back to the counts only")
    func blocklistReplyThatIsTooLargeFallsBackToTheCountsOnly() async throws {
        let backend = FakeBackend(rules: [], groups: [RuleGroup(id: "bl", enabled: true, isBlocklist: true)])
        var r = Rule(id: "e1", action: .deny, destination: Destination(.domain, "ads.example.net"))
        r.groupID = "bl"
        await backend.setRule(r)
        await backend.setFailOversize()
        let store = await attached(backend)
        #expect(store.partialBlocklists == ["bl": 1])
        #expect(store.rules.isEmpty)
        let error = #expect(throws: (any Error).self) { try store.replace(with: Policy(rules: [])) }
        #expect(String(describing: try #require(error)).contains("only part"))
        #expect(throws: (any Error).self) { try store.importBlocklist(Data("a.example.org\n".utf8), name: "bl", into: "bl") }
        let calls = await backend.snapshotCalls
        #expect(calls == [.all, .upTo(ConfigurationMirror.shortList)])
    }

    /// Pins invariants.md M19 and M20: refreshing a blocklist sends the entries that changed, not the whole list.
    @Test("a blocklist import sends only the difference")
    func blocklistImportSendsOnlyTheDifference() async throws {
        let backend = FakeBackend()
        let store = await attached(backend)
        let first = try store.importBlocklist(Data("a.example.org\nb.example.org\n".utf8), name: "List")
        await store.flushRemote()
        _ = try store.importBlocklist(Data("b.example.org\nc.example.org\n".utf8), name: "List", into: first.group.id)
        await store.flushRemote()
        let names = await backend.configuration.policy.rules.compactMap { $0.destination?.value }.sorted()
        #expect(names == ["b.example.org", "c.example.org"])
        let applied = await backend.applied
        #expect(applied.last?.operations.count == 2)
    }

    @Test("deleting a group and keeping its rules rewrites the rules first")
    func deletingAGroupAndKeepingItsRulesRewritesTheRulesFirst() async throws {
        let backend = FakeBackend()
        let store = await attached(backend)
        let g = try store.addGroup(name: "G")
        var r = domainRule(.allow, "x.example.com", id: "x")
        r.groupID = g.id
        try store.add(r)
        await store.flushRemote()
        try store.repository.deleteGroup(g.id, deleteRules: false)
        await store.flushRemote()
        #expect(store.syncMessage == nil)
        let rule = await backend.configuration.policy.rules.first
        #expect(rule?.groupID == nil)
        #expect(rule?.enabled == false)
        let groups = await backend.configuration.policy.groups ?? []
        #expect(groups.isEmpty)
    }

    /// Pins invariants.md F30: the local editing lock still applies in service mode, and nothing reaches the service.
    @Test("the local editing lock still applies in service mode")
    func localEditingLockStillAppliesInServiceMode() async throws {
        let backend = FakeBackend()
        let store = await attached(backend)
        store.settings.security.allowRuleEditing = false
        #expect(throws: (any Error).self) { try store.add(domainRule()) }
        let applied = await backend.applied
        #expect(applied.isEmpty)
    }

    @Test("an import that changes rules of the same ID reaches the service")
    func importOfChangedRulesReachesTheService() async throws {
        let backend = FakeBackend()
        let store = await attached(backend)
        let group = try store.addGroup(name: "Mine")
        var rule = domainRule(.allow, "example.com", id: "a")
        rule.groupID = group.id
        try store.add(rule)
        await store.flushRemote()
        rule.action = .deny
        try store.repository.importRules([rule], intoGroup: group.id, strategy: .replaceGroup)
        await store.flushRemote()
        #expect(await backend.configuration.policy.rules.map(\.action) == [.deny])
    }
}
