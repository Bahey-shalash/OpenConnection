import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import OpenConnectionKit

/// The public lists the app offers, and the ad list that the welcome adds.
@MainActor struct SuggestedListsTests {
    private let list = BuiltInBlocklists.adList

    @Test("every offered list has an address of its own that the service takes, and none is on GitHub's empty HaGeZi account")
    func offeredListsHaveUsableAddresses() throws {
        let lists = BuiltInBlocklists.suggestedSubscriptions
        #expect(Set(lists.map(\.url)).count == lists.count && Set(lists.map(\.id)).count == lists.count && Set(lists.map(\.name)).count == lists.count)
        for list in lists {
            #expect(throws: Never.self, "\(list.id)") { try BlocklistParser.validateSubscriptionURL(list.url) }
            #expect(!list.url.contains("githubusercontent.com/hagezi"), "\(list.id): the account answers 404 since 2026")
        }
        for purpose in SuggestedSubscription.Purpose.allCases { #expect(!BuiltInBlocklists.suggestions(for: purpose).isEmpty, "\(purpose)") }
    }

    @Test("the ad list wished for in the welcome is added once, renewed every week, and lets forwarded links through")
    func wantedAdListIsAddedOnce() async throws {
        let backend = FakeBackend()
        let store = makeStore()
        store.settings.general.adListWanted = true
        try await store.mirror.addWantedAdList()
        #expect(store.settings.general.adListWanted, "it waits while there is no service")
        await store.attach(backend)
        store.settings.general.adListWanted = true
        try await store.mirror.addWantedAdList()
        try await store.mirror.addWantedAdList()
        #expect(store.mirror.status.subscriptions.map(\.descriptor.url) == [list.url])
        #expect(store.mirror.status.subscriptions.first?.descriptor.updateIntervalSeconds == 604_800)
        #expect(!store.settings.general.adListWanted)
        #expect(store.repository.has(list))
        #expect(store.repository.allowedSites.map(\.name) == ["awstrack.me", "rs6.net", "t.co"])
        #expect(store.repository.allowedSites.map(\.includesSubdomains) == [true, true, true])
        let held = await backend.configuration.policy.groups?.first?.exceptions?.map(\.name)
        #expect(held?.sorted() == ["awstrack.me", "rs6.net", "t.co"], "the service has them, not only the screen")

        let added = try #require(store.mirror.status.subscriptions.first)
        try await store.mirror.removeSubscription(added, deleteRules: true)
        try await store.mirror.addWantedAdList()
        #expect(store.mirror.status.subscriptions.isEmpty, "a list the person deleted stays deleted")
    }

    @Test("what was chosen a moment before a list is added, updated or removed is saved and not refused")
    func aChoiceOnItsWayIsNotLost() async throws {
        let backend = FakeBackend()
        let store = makeStore()
        await store.attach(backend)
        // The welcome chooses how strict the firewall is and asks for the ad list in one step.
        try store.repository.use(.strict)
        store.settings.general.adListWanted = true
        try await store.mirror.addWantedAdList()
        await store.flushRemote()
        #expect(store.repository.preset == .strict && !store.lastChangeFailed && store.syncMessage == nil)
        #expect(await backend.configuration.policy.mode == store.repository.policy.mode)
        let added = try #require(store.mirror.status.subscriptions.first)
        let first = try store.repository.addGroup(name: "First").id
        try await store.mirror.updateSubscription(added, force: false)
        let second = try store.repository.addGroup(name: "Second").id
        try await store.mirror.removeSubscription(added, deleteRules: true)
        await store.flushRemote()
        #expect(Set(await backend.configuration.policy.groups?.map(\.id) ?? []) == [first, second])
        #expect(!store.lastChangeFailed && store.syncMessage == nil)
    }

    @Test("a list that was added or removed counts as that although the service's answer got lost")
    func anAnswerThatGotLost() async throws {
        let backend = FakeBackend()
        let store = makeStore()
        await store.attach(backend)
        store.settings.general.adListWanted = true
        await backend.loseNextListAnswer()
        try await store.mirror.addWantedAdList()
        let added = try #require(store.mirror.status.subscriptions.first)
        #expect(store.groupName(added.descriptor.groupID) == list.name && store.repository.has(list))
        #expect(!store.settings.general.adListWanted, "or the next start would add a second one")
        await backend.loseNextListAnswer()
        try await store.mirror.removeSubscription(added, deleteRules: true)
        #expect(store.blocklists.isEmpty && store.mirror.status.subscriptions.isEmpty)
        let group = try store.repository.addGroup(name: "Next").id
        await store.flushRemote()
        #expect(store.repository.groups.map(\.id) == [group] && !store.lastChangeFailed)
    }

    @Test("a list that was added while no answer came is not added again with the next wish")
    func aListAddedInSilence() async throws {
        let backend = FakeBackend()
        let store = makeStore()
        await store.attach(backend)
        store.settings.general.adListWanted = true
        await backend.loseNextListAnswer()
        await backend.setLosesLists(true)
        await #expect(throws: (any Error).self) { try await store.mirror.addWantedAdList() }
        #expect(store.settings.general.adListWanted && !store.repository.has(list), "nobody can tell yet")
        await backend.setLosesLists(false)
        await store.mirror.refreshStatus()
        #expect(store.repository.has(list))
        try await store.mirror.addWantedAdList()
        #expect(store.mirror.status.subscriptions.count == 1 && !store.settings.general.adListWanted)
    }

    @Test("a wish made again for a list that is here adds no second one")
    func aSecondWishAddsNothing() async throws {
        let store = makeStore()
        await store.attach(FakeBackend())
        try await store.mirror.addSubscription(url: list.url, name: "My Ads", kind: .blocklist)
        store.settings.general.adListWanted = true
        try await store.mirror.addWantedAdList()
        #expect(store.mirror.status.subscriptions.count == 1)
        #expect(!store.settings.general.adListWanted)
    }

    @Test("a wish that failed is kept for the next start")
    func aFailedWishIsKept() async throws {
        let store = makeStore()
        let backend = FakeBackend()
        await store.attach(backend)
        await backend.setRefusesLists()
        store.settings.general.adListWanted = true
        await #expect(throws: (any Error).self) { try await store.mirror.addWantedAdList() }
        #expect(store.settings.general.adListWanted)
    }

    @Test("an offered list can be added again after it was removed and its entries kept, by its button and by the welcome")
    func aKeptListDoesNotStandInTheWay() async throws {
        let store = makeStore()
        await store.attach(FakeBackend())
        for _ in 1...2 {
            let added = try await store.mirror.add(list)
            try await store.mirror.removeSubscription(added, deleteRules: false)
        }
        store.settings.general.adListWanted = true
        try await store.mirror.addWantedAdList()
        #expect(store.mirror.status.subscriptions.map(\.descriptor.url) == [list.url])
        let names = store.repository.groupMetadata.values.map(\.name).sorted()
        #expect(names == [list.name, list.name + " 2", list.name + " 3"], "each has a name of its own")
    }

    @Test("unticking the ad list after going back in the welcome takes it away again")
    func untickingLaterTakesTheListAway() async throws {
        let store = makeStore()
        await store.attach(FakeBackend())
        var choice = TourPresetChoice()
        store.settings.general.welcomeShown = true
        choice.begin(in: store.repository)
        choice.blocksAds = true
        choice.make(in: store.repository, history: AppGraph.testing().history)
        _ = await choice.settleAdList(in: store.mirror)
        #expect(store.repository.has(list))
        choice.blocksAds = false
        choice.make(in: store.repository, history: AppGraph.testing().history)
        _ = await choice.settleAdList(in: store.mirror)
        #expect(store.mirror.status.subscriptions.isEmpty)
        #expect(!store.repository.has(list))
        choice.blocksAds = true
        choice.make(in: store.repository, history: AppGraph.testing().history)
        _ = await choice.settleAdList(in: store.mirror)
        #expect(store.repository.has(list), "ticked again, it comes back")
    }

    @Test("an ad list that could not be taken away is said to be still there")
    func aFailedRemovalIsSaid() async throws {
        let store = makeStore()
        await store.attach(FakeBackend())
        var choice = TourPresetChoice()
        store.settings.general.welcomeShown = true
        choice.begin(in: store.repository)
        choice.blocksAds = true
        choice.make(in: store.repository, history: AppGraph.testing().history)
        #expect(await choice.settleAdList(in: store.mirror) == nil)
        choice.blocksAds = false
        choice.make(in: store.repository, history: AppGraph.testing().history)
        store.editingLocked = true
        #expect(await choice.settleAdList(in: store.mirror) != nil)
        #expect(store.repository.has(list))
    }

    @Test("a list the person added by themselves stays when the welcome's box is off")
    func anOwnListStays() async throws {
        let store = makeStore()
        await store.attach(FakeBackend())
        var choice = TourPresetChoice()
        store.settings.general.welcomeShown = true
        choice.begin(in: store.repository)
        choice.blocksAds = false
        try await store.mirror.add(list)
        choice.make(in: store.repository, history: AppGraph.testing().history)
        _ = await choice.settleAdList(in: store.mirror)
        #expect(store.repository.has(list))
    }

    @Test("a list without forwarded links gets no exceptions")
    func otherListsGetNoExceptions() async throws {
        let store = makeStore()
        await store.attach(FakeBackend())
        let army = try #require(BuiltInBlocklists.suggestedSubscriptions.first { $0.id == "phishing-army" })
        try await store.mirror.addSubscription(url: army.url, name: army.name, kind: .blocklist)
        #expect(store.repository.allowedSites.isEmpty)
    }
}
