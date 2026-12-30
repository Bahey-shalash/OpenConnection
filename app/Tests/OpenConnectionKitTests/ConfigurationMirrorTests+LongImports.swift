import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import OpenConnectionKit

/// A long list arrives at the service as a whole or not at all, and so does every other long edit.
extension ConfigurationMirrorTests {
    private static func file(_ numbers: Range<Int>) -> Data { Data(numbers.map { "n\($0).example" }.joined(separator: "\n").utf8) }
    private func attached(_ backend: FakeBackend) async -> RuleStore {
        await backend.setPush(false)
        let store = makeStore()
        await store.attach(backend)
        return store
    }
    private func operations(_ backend: FakeBackend) async -> [Int] { await backend.applied.map(\.operations.count) }

    /// Fails when the list is sent in several changes: somebody else changes the rules after the first of them.
    @Test("a long import that meets another change is there whole or not at all")
    func aLongImportIsThereWholeOrNotAtAll() async throws {
        let backend = FakeBackend()
        let store = await attached(backend)
        await backend.holdNext(.apply)
        let list = try store.importBlocklist(Self.file(0..<5_500), name: "Long").group.id
        while await !backend.isHolding(.apply) { try await Task.sleep(for: .milliseconds(1)) }
        await backend.setRule(domainRule(id: "from elsewhere"))
        await backend.deliver(.apply)
        await store.flushRemote()
        let stored = await backend.configuration.policy.rules.rules(inGroup: list).count
        #expect(stored == 5_500)
        #expect(await operations(backend) == [1])
        #expect(store.repository.groupName(list) == "Long")
    }

    @Test("a long import that is refused leaves no list behind")
    func aRefusedImportLeavesNothing() async throws {
        let backend = FakeBackend()
        let store = await attached(backend)
        await backend.bump()
        let list = try store.importBlocklist(Self.file(0..<5_500), name: "Long").group.id
        await store.flushRemote()
        #expect(store.syncMessage != nil)
        #expect(!store.repository.groups.contains { $0.id == list } && store.rules.isEmpty)
        #expect(await backend.configuration.policy.groups?.isEmpty != false)
    }

    @Test("reading a long list again keeps the entries that were switched off")
    func aRefreshKeepsWhatWasSwitchedOff() async throws {
        let backend = FakeBackend()
        let store = await attached(backend)
        let list = try store.importBlocklist(Self.file(0..<3_000), name: "Long").group.id
        let off = try #require(store.repository.rules(inGroup: list).first { $0.destination?.value == "n2500.example" }).id
        try store.repository.setEnabled(false, ruleIDs: [off])
        await store.flushRemote()
        try store.importBlocklist(Self.file(2_400..<6_000), name: "Long", into: list)
        await store.flushRemote()
        #expect(store.syncMessage == nil)
        #expect(store.rule(off)?.enabled == false)
        let stored = await backend.configuration.policy.rules
        #expect(stored == store.repository.policy.rules, "both sides have the same list")
        #expect(await operations(backend) == [2, 1], "the names go in one operation each time")
    }

    @Test("many names added to a list that has notes keep the notes")
    func addingManyNamesKeepsNotes() async throws {
        let backend = FakeBackend()
        let store = await attached(backend)
        let list = try store.importBlocklist(Self.file(0..<10), name: "Mine").group.id
        var noted = try #require(store.repository.rules(inGroup: list).first)
        noted.notes = "why"
        try store.repository.update(noted)
        await store.flushRemote()
        #expect(try store.repository.addEntries(Self.file(5..<3_000), to: list) == 2_990)
        await store.flushRemote()
        let stored = await backend.configuration.policy.rules
        #expect(stored.rule(noted.id)?.notes == "why")
        #expect(stored.count == 3_000 && stored == store.repository.policy.rules)
        #expect(await operations(backend).last == 2_990, "a list that says more than names is sent entry by entry, in one change")
    }

    @Test("two edits are never sent as one and a half")
    func editsAreNotTakenApart() async throws {
        let backend = FakeBackend()
        let store = await attached(backend)
        let first = (0..<3_000).map { domainRule(.deny, "a\($0).example", id: "a\($0)") }
        let second = (0..<3_000).map { domainRule(.deny, "b\($0).example", id: "b\($0)") }
        try store.repository.add(first)
        try store.repository.add(second)
        try store.add(domainRule(id: "last"))
        await store.flushRemote()
        #expect(await operations(backend) == [3_000, 3_001])
    }

    @Test("an edit with more operations than one change holds is sent as the rules it leaves")
    func aVeryLongEditIsOneOperation() async throws {
        let backend = FakeBackend()
        let store = await attached(backend)
        let list = try store.importBlocklist(Self.file(0..<10_500), name: "Long").group.id
        await store.flushRemote()
        try store.repository.deleteGroup(list, deleteRules: false)
        await store.flushRemote()
        #expect(store.syncMessage == nil)
        #expect(await operations(backend) == [1, 1])
        let stored = await backend.configuration.policy
        #expect(stored.groups?.isEmpty != false && stored.rules.count == 10_500 && stored.rules.allSatisfy { $0.enabled == false && $0.groupID == nil })
    }

    @Test("a list that is too long to be sent is refused before anything changes")
    func aListThatIsTooLongIsRefusedFirst() async throws {
        let backend = FakeBackend()
        let store = await attached(backend)
        let label = String(repeating: "x", count: 60)
        let lines = (0..<44_000).map { "n\($0).\(label).\(label).\(label).example" }
        #expect(throws: StoreError.self) { try store.importBlocklist(Data(lines.joined(separator: "\n").utf8), name: "Long") }
        #expect(store.repository.groups.isEmpty && store.rules.isEmpty)
        await store.flushRemote()
        #expect(await operations(backend).isEmpty)
    }
}

/// Lists the service itself left out after several crashes.
extension ConfigurationMirrorTests {
    @Test("a list the service left out is in no backup, takes no single entry, and an imported file replaces it whole")
    func aListTheServiceLeftOut() async throws {
        let backend = FakeBackend(groups: [RuleGroup(id: "ads", isBlocklist: true)])
        await backend.setRepairs(StorageRepairs(rules: false, settings: false, emptiedLists: [], afterCrashes: true, pausedLists: ["ads"]))
        let store = await attached(backend)
        let refusal = BackupError.refused(RuleRepository.pausedListsMessage)
        #expect(throws: refusal) { try store.exportBackup() }
        #expect(throws: refusal) { try store.repository.compactBackup() }
        #expect(throws: StoreError.self) { try store.repository.addEntries(Self.file(0..<1), to: "ads") }
        #expect(store.rules.isEmpty)
        try store.importBlocklist(Self.file(0..<10), name: "Ads", into: "ads")
        await store.flushRemote()
        let sent = try #require(await backend.applied.last?.operations)
        #expect(sent.count == 1, "one operation that replaces the list, which the service takes")
        guard case .replaceNameList(let group, let names) = sent[0] else {
            Issue.record("sent as single entries: \(sent[0])")
            return
        }
        #expect(group.id == "ads" && names.count == 10)
    }

    /// Loaded again, such a file would have emptied the list.
    @Test("a file of rules and settings is not written without the entries of a long list")
    func noFileWithoutAListsEntries() async throws {
        let backend = FakeBackend(
            rules: Array(BlocklistParser.rules(for: (0..<1_200).map { "n\($0).example" }, groupID: "long")), groups: [RuleGroup(id: "long", isBlocklist: true)])
        await backend.setPush(false)
        let store = makeStore()
        store.mirror.showsLists = { false }
        await store.attach(backend)
        #expect(throws: BackupError.self) { try store.exportBackup() }
        store.mirror.showsLists = { true }
        await store.mirror.loadLists()
        #expect(throws: Never.self) { try store.exportBackup() }
    }
}
