@testable import OpenConnectionKit
import Foundation
import PolicyWire
import PortsTestSupport
import Testing

extension ConfigurationMirrorTests {
    /// Pins invariants.md U23: an online list is added with the manual schedule unless Weekly or Monthly is chosen.
    @Test("an online list is added with the manual schedule unless weekly or monthly is chosen")
    func onlineListIsAddedWithTheManualScheduleByDefault() async throws {
        #expect(SubscriptionInterval.manual.rawValue == 0)
        let backend = FakeBackend()
        let store = makeStore()
        await store.attach(backend)
        let info = try await store.mirror.addSubscription(url: "https://lists.example.org/ads.txt", name: "Ads", kind: .blocklist)
        #expect(info.descriptor.updateIntervalSeconds == 0, "downloaded when added, then only on Update Now")
        let weekly = try await store.mirror.addSubscription(url: "https://lists.example.org/more.txt", name: "More", kind: .blocklist, interval: .weekly)
        #expect(weekly.descriptor.updateIntervalSeconds == 604_800)
    }

    @Test("an online list is added, updated, rescheduled, switched off and removed through the service")
    func onlineListIsAddedUpdatedRescheduledSwitchedOffAndRemovedThroughTheService() async throws {
        let backend = FakeBackend()
        await backend.setPush(true)
        let store = makeStore()
        await store.attach(backend)
        let info = try await store.mirror.addSubscription(
            url: "https://lists.example.org/ads.txt", name: "Ads", kind: .blocklist, interval: .weekly, disableNewAllowRules: false)
        #expect(info.descriptor.updateIntervalSeconds == 604_800)
        #expect(store.mirror.status.subscriptions.count == 1)
        #expect(store.groupName(info.descriptor.groupID) == "Ads")
        #expect(store.blocklists.map(\.id) == [info.descriptor.groupID])
        #expect(store.mirror.subscription(forGroup: info.descriptor.groupID)?.descriptor.id == info.descriptor.id)
        let result = try await store.mirror.updateSubscription(info, force: true)
        #expect(SubscriptionText.outcome(result) == "Updated. 1 rules applied.")
        #expect(store.rules(inGroup: info.descriptor.groupID).count == 1)
        #expect(SubscriptionText.parseCounts(result.info) == ["Cosmetic rules ignored: 12", "Unsupported rules: 3"])
        #expect(SubscriptionText.phase(result.info) == "Up to date")
        try await store.mirror.setSubscriptionSchedule(store.mirror.status.subscriptions[0], .monthly)
        #expect(store.mirror.status.subscriptions[0].descriptor.updateIntervalSeconds == 2_592_000)
        try await store.mirror.setSubscriptionActive(store.mirror.status.subscriptions[0], active: false)
        #expect(store.mirror.status.subscriptions[0].phase == .disabled)
        try await store.mirror.removeSubscription(store.mirror.status.subscriptions[0], deleteRules: true)
        #expect(store.mirror.status.subscriptions.isEmpty)
        #expect(store.rules.isEmpty)
        #expect(store.blocklists.isEmpty)
        let calls = await backend.subscriptionCalls
        #expect(calls.last?.hasPrefix("remove:") == true)
        #expect(calls.last?.hasSuffix(":true") == true)
    }

    @Test("a list from the web that is removed on the Rules page is not updated any more", arguments: [SubscriptionKindWire.blocklist, .ruleGroup])
    func removingAnOnlineListOnTheRulesPage(kind: SubscriptionKindWire) async throws {
        let backend = FakeBackend()
        let store = makeStore()
        let history = ChangeHistory(repository: store.repository, clock: ManualClock())
        await store.attach(backend)
        let online = try await store.mirror.addSubscription(url: "https://lists.example.org/ads.txt", name: "Ads", kind: kind).descriptor
        _ = try await store.mirror.updateSubscription(store.mirror.status.subscriptions[0], force: false)
        try await BlocklistChanges.remove(online.groupID, withRules: true, as: "Remove", saying: "Removed", from: store.mirror, history: history)
        await store.flushRemote()
        #expect(try await backend.subscriptions().isEmpty, "the service would bring it back")
        #expect(store.repository.groups.isEmpty && store.rules.isEmpty && store.mirror.status.subscriptions.isEmpty)
        #expect(history.said?.text == "Removed" && history.said?.offersUndo == false)
    }
    @Test("a list from the web whose entries are kept stops updating and is not said to be removed")
    func keepingTheEntriesOfAnOnlineList() async throws {
        let backend = FakeBackend()
        let store = makeStore()
        let history = ChangeHistory(repository: store.repository, clock: ManualClock())
        await store.attach(backend)
        let online = try await store.mirror.addSubscription(url: "https://lists.example.org/ads.txt", name: "Ads", kind: .blocklist).descriptor
        _ = try await store.mirror.updateSubscription(store.mirror.status.subscriptions[0], force: false)
        try await BlocklistChanges.remove(online.groupID, withRules: false, as: "Remove", saying: "Removed", from: store.mirror, history: history)
        #expect(try await backend.subscriptions().isEmpty)
        #expect(store.groupName(online.groupID) == "Ads" && store.rules(inGroup: online.groupID).count == 1)
        #expect(history.said == nil)
    }
    @Test("a list from the web that was added after a file was loaded stays when the person goes back")
    func goingBackKeepsAnOnlineListAddedSince() async throws {
        let backend = FakeBackend()
        let store = makeStore()
        await store.attach(backend)
        let old = try store.repository.addGroup(name: "Old").id
        let clock = ManualClock()
        let backup = BackupController(store: store, authorizer: FixedAuthorizer(true), vault: NoCopies(), clock: clock)
        try backup.loadRules(try store.exportBackup(), name: "rules.json")
        let online = try await store.mirror.addSubscription(url: "https://lists.example.org/ads.txt", name: "Ads", kind: .blocklist)
        _ = try await store.mirror.updateSubscription(online, force: false)
        try store.repository.deleteGroup(old, deleteRules: true)
        try store.repository.addGroup(name: "Mine", isBlocklist: true)
        try backup.goBack()
        try backup.confirmGoBack()
        await store.flushRemote()
        #expect(store.repository.ruleGroups.map(\.id) == [old] && store.groupName(old) == "Old", "the rest is as it was")
        let list = online.descriptor.groupID
        #expect(store.blocklists.map(\.id) == [list] && store.groupName(list) == "Ads" && store.rules(inGroup: list).count == 1)
        #expect(store.repository.groupMetadata[list]?.subscriptionURL == online.descriptor.url)
    }
    @Test("a list that comes back with a file has no address, because nothing updates it, and can be added from the web again")
    func aListOfAFileIsNotUpdated() async throws {
        let suggested = BuiltInBlocklists.adList
        let store = makeStore()
        await store.attach(FakeBackend())
        let online = try await store.mirror.addSubscription(url: suggested.url, name: "Ads", kind: .blocklist)
        let list = online.descriptor.groupID
        let file = try store.exportBackup()
        try store.repository.importBackup(file, chosenFile: true)
        #expect(store.repository.groupMetadata[list]?.subscriptionURL == suggested.url, "the service fetches it")
        try await store.mirror.removeSubscription(online, deleteRules: true)
        try store.repository.importBackup(file, chosenFile: true)
        #expect(store.groupName(list) == "Ads" && store.repository.groupMetadata[list]?.kind == .imported)
        #expect(store.repository.groupMetadata[list]?.subscriptionURL == nil && !store.repository.has(suggested))
    }
    @Test("an address the app noted of a list goes with a file once the service has said that it does not fetch it, and not before", arguments: [true, false])
    func anOldAddressGoes(serviceAnswers: Bool) async throws {
        let backend = FakeBackend()
        await backend.setLosesLists(!serviceAnswers)
        let store = makeStore()
        await store.attach(backend)
        let list = try store.repository.addGroup(name: "Ads", isBlocklist: true).id
        store.repository.updateGroupMetadata(list) { ($0.kind, $0.subscriptionURL) = (.subscribed, BuiltInBlocklists.adList.url) }
        try store.repository.importBackup(store.exportBackup(), chosenFile: true)
        #expect(store.repository.groupMetadata[list]?.subscriptionURL == (serviceAnswers ? nil : BuiltInBlocklists.adList.url))
        #expect(store.repository.groupMetadata[list]?.kind == (serviceAnswers ? .imported : .subscribed))
    }
    @Test("a file is offered to a list of the person's own, and not to one whose next update would drop it")
    func importingIntoAList() async throws {
        let store = makeStore()
        await store.attach(FakeBackend())
        let online = try await store.mirror.addSubscription(url: "https://lists.example.org/ads.txt", name: "Ads", kind: .blocklist)
        let own = try store.repository.addGroup(name: "Mine", isBlocklist: true).id
        #expect(!BlocklistChanges.takesFiles(online.descriptor.groupID, mirror: store.mirror))
        #expect(BlocklistChanges.takesFiles(own, mirror: store.mirror))
        try await store.mirror.removeSubscription(online, deleteRules: false)
        #expect(BlocklistChanges.takesFiles(online.descriptor.groupID, mirror: store.mirror), "it does not update any more")
    }
    @Test("rules can be put into a group of the person's own, and not into one whose next update would drop them")
    func rulesGoIntoOwnGroups() async throws {
        let store = makeStore()
        let local = try store.repository.addGroup(name: "Mine").id
        #expect(store.repository.groupsTakingRules().map(\.id) == [local], "without the service nothing is fetched")
        await store.attach(FakeBackend())
        let own = try store.repository.addGroup(name: "Own").id
        let online = try await store.mirror.addSubscription(url: "https://lists.example.org/rules.json", name: "Shared", kind: .ruleGroup)
        let fetched = online.descriptor.groupID
        #expect(store.repository.ruleGroups.contains { $0.id == fetched })
        #expect(!store.repository.takesRules(fetched))
        #expect(store.repository.takesRules(own))
        #expect(store.repository.groupsTakingRules().map(\.id) == [own])
        #expect(Set(store.repository.groupsTakingRules(besides: fetched).map(\.id)) == [own, fetched], "a rule of the list names its group")
        try await store.mirror.removeSubscription(online, deleteRules: false)
        #expect(store.repository.takesRules(fetched), "it does not update any more")
    }
    @Test("a list of the person's own is removed with a way back, and the lists from the web stay")
    func removingAnOwnListOnTheRulesPage() async throws {
        let backend = FakeBackend()
        let store = makeStore()
        let history = ChangeHistory(repository: store.repository, clock: ManualClock())
        await store.attach(backend)
        _ = try await store.mirror.addSubscription(url: "https://lists.example.org/ads.txt", name: "Ads", kind: .blocklist)
        let own = try store.repository.addGroup(name: "Mine", isBlocklist: true).id
        try await BlocklistChanges.remove(own, withRules: true, as: "Remove", saying: "Removed", from: store.mirror, history: history)
        await store.flushRemote()
        #expect(try await backend.subscriptions().count == 1)
        #expect(store.blocklists.map { store.groupName($0.id) } == ["Ads"])
        #expect(history.said?.offersUndo == true)
        history.undo()
        #expect(store.groupName(own) == "Mine")
    }

    @Test("a row that is leaving still says what it said, and a failure is not told twice")
    func leavingRowKeepsItsWords() {
        let memory = RowMemory()
        #expect(memory.text("name", isThere: false) { "Unnamed List" } == "Unnamed List")
        #expect(memory.text("name", isThere: true) { "Ads" } == "Ads")
        #expect(memory.text("name", isThere: false) { "Unnamed List" } == "Ads")
        let failure = CommandOutcome(text: "Update failed: no answer.", failed: true)
        #expect(failure.repeats("no answer") && !failure.repeats("another reason") && !failure.repeats(nil))
        #expect(!CommandOutcome(text: "no answer", failed: false).repeats("no answer"))
    }

    @Test(
        "an address that is not a plain HTTPS list address is refused before anything is sent",
        arguments: ["http://example.org/x", "https://u:p@example.org/x", "not a url", "https://example.org/x#f"])
    func addressThatIsNotAPlainHTTPSListAddressIsRefusedBeforeAnythingIsSent(bad: String) async throws {
        let backend = FakeBackend()
        await backend.setPush(true)
        let store = makeStore()
        await store.attach(backend)
        await #expect(throws: (any Error).self, "accepted \(bad)") {
            _ = try await store.mirror.addSubscription(url: bad, name: "Bad", kind: .blocklist)
        }
        let calls = await backend.subscriptionCalls
        #expect(calls.isEmpty)
    }

    @Test("an empty or repeated name, local mode and a locked store are refused")
    func emptyOrRepeatedNameLocalModeAndALockedStoreAreRefused() async throws {
        let backend = FakeBackend()
        await backend.setPush(true)
        let store = makeStore()
        await store.attach(backend)
        await #expect(throws: (any Error).self, "empty name") {
            _ = try await store.mirror.addSubscription(url: "https://example.org/x", name: "  ", kind: .ruleGroup)
        }
        let calls = await backend.subscriptionCalls
        #expect(calls.isEmpty)
        _ = try await store.mirror.addSubscription(url: "https://example.org/x", name: "One", kind: .ruleGroup)
        await #expect(throws: (any Error).self, "duplicate name") {
            _ = try await store.mirror.addSubscription(url: "https://example.org/y", name: "one", kind: .ruleGroup)
        }
        let local = makeStore()
        let localError = await #expect(throws: (any Error).self, "local mode") {
            _ = try await local.mirror.addSubscription(url: "https://example.org/x", name: "L", kind: .blocklist)
        }
        #expect(String(describing: try #require(localError)).contains("background service"))
        store.settings.security.allowRuleEditing = false
        await #expect(throws: StoreError.locked, "locked") {
            _ = try await store.mirror.addSubscription(url: "https://example.org/z", name: "Locked", kind: .blocklist)
        }
    }
}

/// Keeps nothing, and says that it did.
private struct NoCopies: BackupVaulting {
    func saveCopy(lsbackup: Data, appState: Data, now: Date) throws -> URL { URL(fileURLWithPath: "/copies/x.lsbackup") }
    func copies() -> [URL] { [] }
}
