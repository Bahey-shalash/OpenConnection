import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import OpenConnectionKit

/// The app has the entries of a long list only while a window can show them. Everything that asks about a list still gets an answer.
extension ConfigurationMirrorTests {
    private static let long = BlocklistParser.rules(for: (0..<1_200).map { "n\($0).example" }, groupID: "long")
    private static let mine = BlocklistParser.rules(for: ["mine.example"], groupID: "mine")
    private func backend() async -> FakeBackend {
        let backend = FakeBackend(
            rules: [domainRule(id: "own")] + Self.long + Self.mine, groups: [RuleGroup(id: "long", isBlocklist: true), RuleGroup(id: "mine", isBlocklist: true)]
        )
        await backend.setPush(false)
        return backend
    }

    @Test("without a window a long list is a number and a short one is here")
    func withoutAWindowALongListIsANumber() async throws {
        let backend = await backend()
        let store = makeStore()
        var hasWindow = false
        store.mirror.showsLists = { hasWindow }
        await store.attach(backend)
        #expect(store.rules.map(\.id) == ["own"] + Self.mine.map(\.id))
        #expect(store.partialBlocklists == ["long": 1_200])
        #expect(store.repository.listedRules.among([Self.long[3].id, "own"]) == [Self.long[3].id], "an entry is known as one without being here")

        hasWindow = true
        await store.mirror.loadLists()
        #expect(store.partialBlocklists.isEmpty)
        #expect(store.repository.rules(inGroup: "long") == Self.long)
        await store.mirror.loadLists()
        let calls = await backend.snapshotCalls
        #expect(calls == [.upTo(ConfigurationMirror.shortList), .all], "nothing is read twice")
    }

    @Test("a window that opens while the app connects gets the lists")
    func aWindowDuringTheConnectionGetsTheLists() async throws {
        let backend = await backend()
        let store = makeStore()
        var asked = 0
        // The window opens after the first question.
        store.mirror.showsLists = {
            asked += 1
            return asked > 1
        }
        await store.attach(backend)
        #expect(store.partialBlocklists.isEmpty)
        #expect(store.repository.rules(inGroup: "long").count == 1_200)
    }

    @Test("letting go of the lists keeps what is written down about rules, and an edit still goes through")
    func lettingGoKeepsTheRest() async throws {
        let backend = await backend()
        let store = makeStore()
        var hasWindow = true
        store.mirror.showsLists = { hasWindow }
        await store.attach(backend)
        store.repository.approveNot([Self.long[5].id])
        hasWindow = false
        store.mirror.letGoOfLists()
        #expect(store.partialBlocklists == ["long": 1_200])
        #expect(store.rules.count == 2)
        #expect(store.mirror.pendingOps.isEmpty, "nothing of this is a change")
        try store.add(domainRule(.deny, "new.example", id: "new"))
        await store.flushRemote()
        #expect(store.syncMessage == nil)
        let kept = await backend.configuration.policy.rules.rules(inGroup: "long").count
        #expect(kept == 1_200)
        await store.mirror.reloadConfiguration()
        #expect(store.partialBlocklists == ["long": 1_200] && store.rules.count == 3)
        hasWindow = true
        await store.mirror.loadLists()
        #expect(store.metadata(for: Self.long[5].id).approved == false)
    }

    @Test("lists of the local file stay when no service holds them")
    func localListsStay() throws {
        let store = makeStore()
        try store.importBlocklist(Data((0..<1_200).map { "n\($0).example" }.joined(separator: "\n").utf8), name: "Long")
        store.mirror.letGoOfLists()
        #expect(store.rules.count == 1_200)
        #expect(store.partialBlocklists.isEmpty)
    }
}
