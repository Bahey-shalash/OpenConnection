import Foundation
import PolicyCore
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// The lists that ship with the app, and the person's own list, through a backup and back.
extension BackupControllerTests {
    /// A store with the first list of the catalogue, read from a file the test changes as a new version of the app would.
    @MainActor private final class ShippedList {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let item = BuiltInBlocklists.catalogue[0]
        let store: RuleStore
        let group: String

        init(_ store: RuleStore, names: String) throws {
            self.store = store
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(names.utf8).write(to: folder.appendingPathComponent(item.id + ".txt"))
            group = try store.repository.installBuiltIn(item, from: folder).id
        }
        deinit { try? FileManager.default.removeItem(at: folder) }
        /// The first start of an app whose file says this.
        func update(to names: String, build: Int = BuiltInBlocklists.bundledBuild) throws {
            try Data(names.utf8).write(to: folder.appendingPathComponent(item.id + ".txt"))
            try start(build: build)
        }
        func start(build: Int = BuiltInBlocklists.bundledBuild) throws { try store.repository.refreshBuiltInBlocklists(from: folder, build: build) }
        func add(_ name: String) throws { try store.repository.addEntries(Data((name + "\n").utf8), to: group) }
        func names() throws -> [String] {
            let list = try #require(store.repository.builtInGroup(item.id))
            return store.rules(inGroup: list.id).compactMap { $0.destination?.value }.sorted()
        }
    }

    /// A file of a version that did not note what the app had read of its lists.
    private func withoutNotes(_ backup: Data) throws -> Data {
        var file = try #require(JSONSerialization.jsonObject(with: backup) as? [String: Any])
        var defaults = try #require(file["globalDefaults"] as? [String: Any])
        defaults["openconnection-lists"] = nil
        file["globalDefaults"] = defaults
        return try JSONSerialization.data(withJSONObject: file)
    }
    private func backup(of store: RuleStore) throws -> Data {
        try BackupController(store: store, vault: NoVault(), clock: ManualClock(now: FixedAppState.created)).exportBackup(lossless: true).data
    }
    private func restore(_ backup: Data, into store: RuleStore) throws {
        try store.restoreBackup(LSBackup.import(backup, options: LSBackupImportOptions(now: FixedAppState.created)))
    }

    @Test("a name the app dropped and the person added back stays after a restore", arguments: [true, false])
    func aNameAddedBackStays(noted: Bool) throws {
        let list = try ShippedList(makeStore(), names: "a.example\ngone.example\n")
        try list.update(to: "a.example\n")
        #expect(try list.names() == ["a.example"])
        try list.add("gone.example")
        let file = try backup(of: list.store)
        try restore(noted ? file : withoutNotes(file), into: list.store)
        try list.start()
        #expect(try list.names() == ["a.example", "gone.example"])
    }

    @Test("a name the app itself dropped goes again after a restore onto a Mac with a newer version, what the person changed stays")
    func aNewerAppDropsItsOwnNames() throws {
        let old = try ShippedList(makeStore(), names: "a.example\ngone.example\nunwanted.example\n")
        try old.add("mine.example")
        try old.store.delete(ruleIDs: old.store.rules(inGroup: old.group).filter { $0.destination?.value == "unwanted.example" }.map(\.id))
        let file = try backup(of: old.store)
        // The newer version never had the name, so only the file knows whose it is.
        let new = try ShippedList(makeStore(), names: "a.example\nnew.example\nunwanted.example\n")
        try restore(file, into: new.store)
        #expect(try new.names() == ["a.example", "gone.example", "mine.example"])
        try new.start()
        #expect(try new.names() == ["a.example", "mine.example", "new.example"])
    }

    @Test("without the notes nothing tells whose name it is, and it goes on being blocked")
    func aFileWithoutNotesKeepsTheName() throws {
        let old = try ShippedList(makeStore(), names: "a.example\ngone.example\n")
        let file = try withoutNotes(backup(of: old.store))
        let new = try ShippedList(makeStore(), names: "a.example\n")
        try restore(file, into: new.store)
        try new.start()
        #expect(try new.names() == ["a.example", "gone.example"])
    }

    @Test("an older version of the app does not take back what a newer one brought in the file")
    func anOlderAppLeavesTheNewerList() throws {
        let newer = try ShippedList(makeStore(), names: "a.example\n")
        try newer.update(to: "a.example\nnew.example\n", build: 9)
        let older = try ShippedList(makeStore(), names: "a.example\n")
        try restore(backup(of: newer.store), into: older.store)
        try older.start(build: 8)
        #expect(try older.names() == ["a.example", "new.example"])
        try older.start(build: 10)
        #expect(try older.names() == ["a.example"], "a later version whose file lacks the name")
    }

    /// What is known about an entry of a list lasts until the app quits, so the page must not promise more.
    @Test("the review page counts the new rules that stay new, not the entries of lists")
    func newEntriesOfListsAreNotCounted() throws {
        let store = makeStore()
        store.settings.advanced.markNewBlocklistEntriesUnapproved = true
        try store.importBlocklist(Data("a.example\nb.example\n".utf8), name: "Ads")
        try store.repository.add(domainRule(.allow, "new.example", id: "new"), approved: false)
        let wizard = BackupController(store: store, vault: NoVault(), clock: ManualClock(now: FixedAppState.created))
        wizard.choose(data: try backup(of: store), name: "mine.lsbackup")
        #expect(wizard.preview?.configuration.policy.rules.individual.count { $0.isApproved == false } == 3)
        #expect(wizard.newRules == 1)
    }

    /// The person's own list, and one from elsewhere that is called the same and has a description.
    private func twoListsOfOneName(ownFirst: Bool) throws -> RuleStore {
        let store = makeStore()
        if ownFirst { try store.repository.blockSite("one.example") }
        let other = try store.importBlocklist(Data("two.example\n".utf8), name: ownFirst ? "Other" : "My Blocklist").group.id
        store.repository.updateGroupMetadata(other) { ($0.name, $0.details) = ("My Blocklist", "From a friend") }
        if !ownFirst { try store.repository.blockSite("one.example") }
        return store
    }

    @Test("of two lists with the name of the person's own one, only that becomes theirs on another Mac", arguments: [true, false])
    func onlyOneListBecomesMine(ownFirst: Bool) throws {
        let target = makeStore()
        try restore(backup(of: twoListsOfOneName(ownFirst: ownFirst)), into: target)
        let own = try #require(target.repository.ownBlocklist)
        #expect(target.rules(inGroup: own.id).compactMap { $0.destination?.value } == ["one.example"])
        let kinds = target.repository.blocklists.filter { $0.id != own.id }.map { target.repository.groupMetadata[$0.id]?.kind }
        #expect(kinds == [.imported], "the other one is a list like any other")
    }

    /// The command line restores only the configuration, so the app finds groups it has noted nothing about.
    @Test("after a restore on the command line the person's own list is theirs too, and only that")
    func theOwnListIsFoundInAConfigurationWithoutNotes() throws {
        let store = makeStore()
        try restore(backup(of: twoListsOfOneName(ownFirst: false)), into: store)
        store.repository.groupMetadata = [:]
        store.repository.reconcileMetadata()
        let own = try #require(store.repository.ownBlocklist)
        #expect(store.rules(inGroup: own.id).compactMap { $0.destination?.value } == ["one.example"])
        #expect(store.repository.groupMetadata.values.map(\.kind).sorted { $0.rawValue < $1.rawValue } == [.local, .subscribed])
        // One that turns up while there is an own list stays a list like any other.
        let other = try #require(store.repository.blocklists.first { $0.id != own.id }).id
        store.repository.groupMetadata[other] = nil
        store.repository.reconcileMetadata()
        #expect(store.repository.groupMetadata[other]?.kind == .subscribed)
    }
}

private struct NoVault: BackupVaulting {
    func saveCopy(lsbackup: Data, appState: Data, now: Date) throws -> URL { URL(fileURLWithPath: "/vault/copy.lsbackup") }
    func copies() -> [URL] { [] }
}
