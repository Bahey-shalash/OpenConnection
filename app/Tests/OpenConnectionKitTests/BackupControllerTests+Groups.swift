import Foundation
import PolicyCore
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// What the app keeps beside the rules of a group (its name, its kind, where a list comes from) through a restore and a loaded file.
extension BackupControllerTests {
    private func wizard(_ store: RuleStore) -> BackupController {
        BackupController(store: store, authorizer: FixedAuthorizer(true), vault: DiscardingVault(), clock: ManualClock(now: FixedAppState.created))
    }

    private func restore(backup: Data, into store: RuleStore) throws {
        try store.restoreBackup(LSBackup.import(backup, options: LSBackupImportOptions(now: FixedAppState.created)))
    }

    private func shippedList(in store: RuleStore) throws -> String {
        let list = try store.importBlocklist(Data("track.example\n".utf8), name: "Telemetry · Google").group.id
        store.repository.updateGroupMetadata(list) { ($0.kind, $0.builtInID) = (.builtIn, "google") }
        return list
    }

    private func ownGroups(in store: RuleStore) throws -> (own: String, imported: String, shipped: String) {
        let own = try store.addGroup(name: "Work", details: "For the office").id
        let imported = try store.importBlocklist(Data("ads.example\n".utf8), name: "My Blocklist").group.id
        return (own, imported, try shippedList(in: store))
    }

    private func expectKept(_ ids: (own: String, imported: String, shipped: String), in store: RuleStore) {
        #expect(store.groupName(ids.own) == "Work")
        #expect(store.repository.groupMetadata[ids.own]?.details == "For the office")
        #expect(store.repository.groupMetadata[ids.own]?.kind == .local)
        #expect(store.groupName(ids.imported) == "My Blocklist")
        #expect(store.repository.groupMetadata[ids.imported]?.kind == .imported)
        #expect(store.groupName(ids.shipped) == "Telemetry · Google")
        #expect(store.repository.groupMetadata[ids.shipped]?.kind == .builtIn)
        #expect(store.repository.groupMetadata[ids.shipped]?.builtInID == "google")
        #expect(store.rules.count == 2, "what the lists block is still blocked")
    }

    @Test("a restore keeps the names and kinds of the groups, here and on a Mac that has its own lists", arguments: [false, true])
    func restoreKeepsTheNamesOfTheGroups(anotherMac: Bool) throws {
        let origin = makeStore()
        let ids = try ownGroups(in: origin)
        let backup = try wizard(origin).exportBackup(lossless: true).data
        let target = anotherMac ? makeStore() : origin
        // The app installs its own lists at the first start, under other identifiers.
        if anotherMac { _ = try shippedList(in: target) }
        try restore(backup: backup, into: target)
        expectKept(ids, in: target)
    }

    /// Version 1.0 wrote no names into its backups.
    @Test("a backup without names keeps the names this Mac has")
    func aBackupWithoutNamesKeepsTheNamesHeld() throws {
        let store = makeStore()
        let ids = try ownGroups(in: store)
        let options = LSBackupExportOptions(exportDate: FixedAppState.created, includeCloneExtensions: true, additionalUserIDs: [getuid()])
        try restore(backup: LSBackup.export(store.configuration, options: options).data, into: store)
        expectKept(ids, in: store)
    }

    @Test("loading a chosen file keeps the online lists it lacks, with their names and addresses")
    func loadingAFileKeepsOnlineLists() async throws {
        let store = makeStore()
        await store.attach(FakeBackend())
        let held = try await store.mirror.addSubscription(url: "https://lists.example.org/ads.txt", name: "Ads", kind: .blocklist)
        try wizard(store).loadRules(try makeStore().exportBackup(), name: "rules.json")
        #expect(store.blocklists.contains { $0.id == held.descriptor.groupID })
        #expect(store.groupName(held.descriptor.groupID) == "Ads")
        #expect(store.repository.groupMetadata[held.descriptor.groupID]?.subscriptionURL == held.descriptor.url)
    }

    /// A list that the command line added has no address among the app's notes; only the service knows that it is one it fetches.
    @Test("a list only the service knows as an online one stays through a restore")
    func aListOnlyTheServiceKnowsStays() async throws {
        let store = makeStore()
        await store.attach(FakeBackend())
        let backup = try wizard(store).exportBackup(lossless: true).data
        let held = try await store.mirror.addSubscription(url: "https://lists.example.org/ads.txt", name: "Ads", kind: .blocklist)
        let list = held.descriptor.groupID
        store.repository.updateGroupMetadata(list) { ($0.subscriptionURL, $0.kind) = (nil, .imported) }
        try restore(backup: backup, into: store)
        #expect(store.blocklists.contains { $0.id == list })
        #expect(store.repository.groupMetadata[list]?.kind == .subscribed)
        #expect(store.repository.groupMetadata[list]?.subscriptionURL == held.descriptor.url)
    }

    /// The service refuses a rule for a profile that does not exist, and with it the whole restore.
    @Test("a kept list leaves behind the rules of a profile that goes with the restore")
    func aKeptListDropsTheRulesOfAProfileThatGoes() async throws {
        let store = makeStore()
        await store.attach(FakeBackend())
        let backup = try wizard(store).exportBackup(lossless: true).data
        let held = try await store.mirror.addSubscription(url: "https://lists.example.org/team.lsrules", name: "Team", kind: .ruleGroup)
        try store.addProfile(Profile(id: "travel", name: "Travel"))
        var exception = domainRule(.allow, "good.example.com", id: "travel-exception")
        exception.groupID = held.descriptor.groupID
        exception.profileID = "travel"
        try store.add(exception, approved: true)
        try restore(backup: backup, into: store)
        #expect(store.repository.groups.contains { $0.id == held.descriptor.groupID })
        #expect(!store.rules.contains { $0.id == "travel-exception" })
    }
}

private struct DiscardingVault: BackupVaulting {
    func saveCopy(lsbackup: Data, appState: Data, now: Date) throws -> URL { URL(fileURLWithPath: "/vault/copy.lsbackup") }
    func copies() -> [URL] { [] }
}
