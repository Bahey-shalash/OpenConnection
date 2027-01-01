import Foundation
import PolicyCore
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// What the app keeps beside the rules of a group (its name, its kind, where a list comes from) through a restore and a loaded file.
extension BackupControllerTests {
    /// By default no other user number has an account here, whatever accounts the machine that runs the tests has.
    private func wizard(_ store: RuleStore, hasAccount: @escaping (UInt32) -> Bool = { _ in false }) -> BackupController {
        BackupController(
            store: store, authorizer: FixedAuthorizer(true), vault: DiscardingVault(), clock: ManualClock(now: FixedAppState.created),
            hasAccount: hasAccount)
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

    /// Every blocklist was counted as a rule group, so a person without a group read that the file holds many.
    @Test("the review counts a blocklist as a blocklist and not as a rule group")
    func theReviewCountsListsApart() throws {
        let store = try makeStore()
        func contents() throws -> String {
            let review = wizard(store)
            review.choose(data: try review.exportBackup(lossless: true).data, name: "one")
            return try #require(review.preview).contents
        }
        #expect(try contents().hasSuffix("Rule groups: 0. Blocklists: 0."))
        _ = try ownGroups(in: store)
        #expect(try contents() == "2 of 2 rules can be restored. Profiles: 0. Rule groups: 1. Blocklists: 2.")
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

    @Test("what a shipped list gained after a backup comes back at the next start after restoring it, what the person removed does not")
    func restoreLetsAShippedListCatchUp() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let item = BuiltInBlocklists.catalogue[0]
        func ship(_ names: String) throws { try Data(names.utf8).write(to: folder.appendingPathComponent(item.id + ".txt")) }
        let store = makeStore()
        try ship("a.example\nb.example\ngone.example\n")
        let group = try store.repository.installBuiltIn(item, from: folder)
        func names() -> [String] { store.rules(inGroup: group.id).compactMap { $0.destination?.value }.sorted() }
        try store.delete(ruleIDs: [try #require(store.rules(inGroup: group.id).first { $0.destination?.value == "b.example" }).id])
        let backup = try wizard(store).exportBackup(lossless: true).data
        try ship("a.example\nb.example\nc.example\n")
        try store.repository.refreshBuiltInBlocklists(from: folder)
        #expect(names() == ["a.example", "c.example"], "the newer file dropped a name and gained one")
        try restore(backup: backup, into: store)
        #expect(names() == ["a.example", "gone.example"])
        try store.repository.refreshBuiltInBlocklists(from: folder)
        #expect(names() == ["a.example", "c.example"])
    }

    @Test("a site the person added to a shipped list stays after a restore, whatever the app's file says")
    func restoreKeepsAnOwnSiteInAShippedList() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let item = BuiltInBlocklists.catalogue[0]
        func ship(_ names: String) throws { try Data(names.utf8).write(to: folder.appendingPathComponent(item.id + ".txt")) }
        let store = makeStore()
        try ship("a.example\n")
        let group = try store.repository.installBuiltIn(item, from: folder)
        func names() -> [String] { store.rules(inGroup: group.id).compactMap { $0.destination?.value }.sorted() }
        try store.repository.addEntries(Data("mine.example\n".utf8), to: group.id)
        let backup = try wizard(store).exportBackup(lossless: true).data
        try store.delete(ruleIDs: [try #require(store.rules(inGroup: group.id).first { $0.destination?.value == "mine.example" }).id])
        try restore(backup: backup, into: store)
        try store.repository.refreshBuiltInBlocklists(from: folder)
        #expect(names() == ["a.example", "mine.example"], "the next start with the same file")
        try ship("a.example\nb.example\n")
        try store.repository.refreshBuiltInBlocklists(from: folder)
        #expect(names() == ["a.example", "b.example", "mine.example"], "the next version of the app")
    }

    @Test("a rule nobody has approved yet stays new through a restore, and the review page says how many there are", arguments: [true, false])
    func restoreKeepsRulesNew(lossless: Bool) async throws {
        let store = makeStore()
        try store.repository.add(domainRule(.allow, "new.example", id: "new"), approved: false)
        try store.repository.add(domainRule(.deny, "old.example", id: "old"), approved: true)
        // A file without the additions of this app gives every rule a new identifier.
        func id(_ site: String) throws -> String { try #require(store.rules.individual.first { $0.destination?.value == site }).id }
        func isNew(_ site: String) throws -> Bool { !store.repository.metadata(for: try id(site)).approved }
        let backup = try wizard(store).exportBackup(lossless: lossless).data
        let wizard = wizard(store)
        wizard.choose(data: backup, name: "mine.lsbackup")
        #expect(wizard.newRules == 1)
        await wizard.performImport()
        #expect(try isNew("new.example") && !isNew("old.example"))
        store.repository.approve(ruleIDs: [try id("new.example")])
        wizard.choose(data: try wizard.exportBackup(lossless: lossless).data, name: "later.lsbackup")
        #expect(wizard.newRules == 0, "approved after the restore, so approved in the next backup")
        await wizard.performImport()
        #expect(try !isNew("new.example"))
    }

    @Test("the note about a file of another version is translated", .shippedCatalogue("de"))
    func noteAboutAnotherVersionIsTranslated() throws {
        let store = makeStore()
        try store.add(domainRule())
        let export = try wizard(store).exportBackup(lossless: true)
        var fields = try #require(JSONSerialization.jsonObject(with: export.data) as? [String: Any])
        fields["bundleVersion"] = 1
        let other = try JSONSerialization.data(withJSONObject: fields)
        let wizard = wizard(store)
        wizard.choose(data: other, name: "x.lsbackup")
        #expect(wizard.versionNote?.hasPrefix("Die Datei stammt von einer anderen Version") == true, "\(wizard.versionNote ?? "none")")
        #expect(wizard.versionNote?.contains("(1 statt ") == true)
    }

    @Test("the sites I blocked are still mine after a restore on another Mac, and more can be blocked")
    func restoreKeepsMyBlocklistMine() throws {
        let origin = makeStore()
        try origin.repository.blockSite("one.example")
        let target = makeStore()
        try restore(backup: wizard(origin).exportBackup(lossless: true).data, into: target)
        try target.repository.blockSite("two.example")
        #expect(target.repository.myBlockedRules.compactMap { $0.destination?.value } == ["one.example", "two.example"])
        #expect(target.repository.blocklists.count == 1)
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

    @Test("a kept list forgets the profiles that go with the restore, and allows nothing everywhere for that")
    func aKeptListForgetsTheProfilesThatGo() async throws {
        let store = makeStore()
        await store.attach(FakeBackend())
        try store.addProfile(Profile(id: "home", name: "Home"))
        await store.flushRemote()
        let backup = try wizard(store).exportBackup(lossless: true).data
        let held = try await store.mirror.addSubscription(url: "https://lists.example.org/ads.txt", name: "Ads", kind: .blocklist)
        let list = held.descriptor.groupID
        try store.addProfile(Profile(id: "travel", name: "Travel"))
        try store.repository.allowSite("one.example.com", profiles: ["travel"])
        try store.repository.allowSite("two.example.com", profiles: ["home", "travel"])
        try store.repository.setGroup(list, disabled: true, inProfile: "travel")
        await store.flushRemote()
        try restore(backup: backup, into: store)
        let group = try #require(store.repository.groups.first { $0.id == list })
        #expect(group.exceptions?.map(\.name) == ["two.example.com"])
        #expect(group.exceptions?.first?.profiles == ["home"])
        #expect(group.disabledInProfiles == nil)
    }

    @Test("a file that the service refuses after all is not shown as loaded")
    func aRefusedFileIsNotShownAsLoaded() async throws {
        let store = makeStore()
        let backend = FakeBackend()
        await store.attach(backend)
        let other = makeStore()
        try other.add(domainRule(.deny, "ads.example.com", id: "theirs"), approved: true)
        let wizard = wizard(store)
        await backend.loseNextAnswer(.changeNotMade)
        try wizard.loadRules(try other.exportBackup(), name: "rules.json")
        await #expect(throws: (any Error).self) { try await wizard.confirmLoaded() }
        #expect(wizard.loaded == nil)
    }

    @Test("a refused file is not shown as loaded although a later change was accepted before anyone asked")
    func aRefusedFileStaysRefusedAfterALaterChange() async throws {
        let store = makeStore()
        let backend = FakeBackend()
        await store.attach(backend)
        let wizard = wizard(store)
        await backend.loseNextAnswer(.changeNotMade)
        await backend.failReads(10)
        try wizard.loadRules(try makeStore().exportBackup(), name: "rules.json")
        await store.flushRemote()
        try store.add(domainRule(.deny, "later.example.com", id: "later"), approved: true)
        await store.flushRemote()
        await #expect(throws: (any Error).self) { try await wizard.confirmLoaded() }
        #expect(wizard.loaded == nil)
    }

    @Test("a way back that the service refused can be tried again")
    func aRefusedWayBackStays() async throws {
        let store = makeStore()
        let backend = FakeBackend()
        await store.attach(backend)
        let other = makeStore()
        try other.add(domainRule(.deny, "ads.example.com", id: "theirs"), approved: true)
        let wizard = wizard(store)
        try wizard.loadRules(try other.exportBackup(), name: "rules.json")
        try await wizard.confirmLoaded()
        await backend.loseNextAnswer(.changeNotMade)
        try wizard.goBack()
        await #expect(throws: BackupError.self) { try await wizard.confirmWentBack() }
        #expect(store.repository.rule("theirs") != nil, "the service kept what was loaded")
        #expect(wizard.loaded != nil)

        try wizard.goBack()
        if wizard.goBackCopyPath != nil { try wizard.confirmGoBack() }
        try await wizard.confirmWentBack()
        #expect(store.repository.rule("theirs") == nil)
        #expect(wizard.loaded == nil)
    }

    @Test("what the service refused before it was disconnected does not count against a file loaded afterwards")
    func aRefusalBeforeDisconnectingDoesNotStick() async throws {
        let store = makeStore()
        let backend = FakeBackend()
        await store.attach(backend)
        await backend.loseNextAnswer(.changeNotMade)
        try store.add(domainRule(.deny, "ads.example.com", id: "mine"), approved: true)
        await store.flushRemote()
        store.mirror.detach()
        let wizard = wizard(store)
        try wizard.loadRules(try makeStore().exportBackup(), name: "rules.json")
        try await wizard.confirmLoaded()
        #expect(wizard.loaded != nil)
    }

    @Test("a rule moved into an online list after the file was saved is there once after the file comes back", arguments: [false, true])
    func aMovedRuleIsNotThereTwice(loaded: Bool) async throws {
        let store = makeStore()
        await store.attach(FakeBackend())
        try store.add(domainRule(.deny, "ads.example.com", id: "mine"), approved: true)
        await store.flushRemote()
        let file = loaded ? try store.exportBackup() : try wizard(store).exportBackup(lossless: true).data
        let held = try await store.mirror.addSubscription(url: "https://lists.example.org/team.lsrules", name: "Team", kind: .ruleGroup)
        var moved = try #require(store.repository.rule("mine"))
        moved.groupID = held.descriptor.groupID
        try store.update(moved)
        await store.flushRemote()
        if loaded { try wizard(store).loadRules(file, name: "rules.json") } else { try restore(backup: file, into: store) }
        await store.flushRemote()
        #expect(store.rules.filter { $0.id == "mine" }.map(\.groupID) == [nil], "as the file has it")
        #expect(!store.lastChangeFailed, "\(store.syncMessage ?? "")")
        #expect(store.repository.groups.contains { $0.id == held.descriptor.groupID })
    }
}

extension BackupControllerTests {
    /// A backup made under the user number `owner` with these rules, as another account or another Mac writes it.
    private func backup(exportedBy exporter: UInt32, rulesOf owners: [UInt32?]) throws -> Data {
        let rules = owners.enumerated().map { index, owner in
            var rule = domainRule(.deny, "blocked\(index).example", id: "rule-\(index)")
            rule.userID = owner
            return rule
        }
        let options = LSBackupExportOptions(exportDate: FixedAppState.created, includeCloneExtensions: true, additionalUserIDs: [exporter])
        return try LSBackup.export(Configuration(policy: Policy(rules: rules)), options: options).data
    }

    private func isBlocked(_ host: String, in store: RuleStore) throws -> Bool {
        var engine = try PolicyEngine(policy: store.configuration.policy)
        let flow = Flow(
            id: "flow", process: ProcessIdentity(path: "/usr/bin/curl"), userID: getuid(), direction: .outgoing, transport: .tcp,
            remoteAddress: "192.0.2.9", remotePort: 443, verifiedHostnames: [host], timestamp: FixedAppState.created)
        return engine.evaluate(flow).action == .deny
    }

    @Test("rules of the one user a backup comes from become those of the person who restores it")
    func rulesOfAnotherNumberBecomeMine() async throws {
        let old = getuid() + 1
        let store = makeStore()
        let wizard = wizard(store)
        wizard.choose(data: try backup(exportedBy: old, rulesOf: [old, nil]), name: "old.lsbackup")
        #expect(wizard.ownerNotes == ["Made under another user account. Rules that now apply to you: 1."])
        await wizard.performImport()
        #expect(try isBlocked("blocked0.example", in: store), "a blocked place stays blocked after the move")
        #expect(store.rules.map(\.userID) == [getuid(), nil], "a rule for everyone stays one, and nothing else becomes one")
    }

    /// The other account may be a living one: on this Mac, or on a new Mac where the old number is someone else's.
    @Test("rules of a number that has an account on this Mac move only when the person says so", arguments: [false, true])
    func rulesOfALivingAccountStayUnlessTaken(taken: Bool) async throws {
        let other = getuid() + 1
        let store = makeStore()
        let wizard = wizard(store) { _ in true }
        wizard.choose(data: try backup(exportedBy: other, rulesOf: [other, nil]), name: "theirs.lsbackup")
        #expect(wizard.ownerNotes == ["Rules that belong to other users and do not apply to you: 1."])
        #expect(wizard.mayTakeOver && !wizard.takesOver, "offered, and off until chosen")
        wizard.takesOver = taken
        await wizard.performImport()
        #expect(store.rules.map(\.userID) == [taken ? getuid() : other, nil])
    }

    @Test("rules of further users stay theirs, and the review page says how many")
    func rulesOfFurtherUsersStayTheirs() async throws {
        let others = [getuid() + 1, getuid() + 2]
        let store = makeStore()
        let wizard = wizard(store)
        wizard.choose(data: try backup(exportedBy: others[0], rulesOf: others), name: "two.lsbackup")
        #expect(wizard.ownerNotes == ["Rules that belong to other users and do not apply to you: 2."])
        await wizard.performImport()
        #expect(store.rules.map(\.userID) == others)
        #expect(try !isBlocked("blocked0.example", in: store))
    }

    @Test("a backup of this account leaves another user's rules alone")
    func aBackupOfThisAccountMovesNothing() async throws {
        let child = getuid() + 1
        let store = makeStore()
        let wizard = wizard(store)
        wizard.choose(data: try backup(exportedBy: getuid(), rulesOf: [child]), name: "mine.lsbackup")
        #expect(wizard.ownerNotes == ["Rules that belong to other users and do not apply to you: 1."])
        #expect(!wizard.mayTakeOver)
        await wizard.performImport()
        #expect(store.rules.map(\.userID) == [child])
    }

    @Test("a loaded file takes over the rules of a user number that has no account here", arguments: [false, true])
    func aLoadedFileTakesOverANumberWithoutAccount(hasAccount: Bool) throws {
        let old = getuid() + 1
        let source = makeStore()
        var rule = domainRule(.deny, "blocked.example", id: "rule")
        rule.userID = old
        try source.add(rule, approved: true)
        let store = makeStore()
        let wizard = BackupController(
            store: store, authorizer: FixedAuthorizer(true), vault: DiscardingVault(), clock: ManualClock(now: FixedAppState.created),
            hasAccount: { _ in hasAccount })
        try wizard.loadRules(try source.exportBackup(), name: "old.json")
        #expect(store.rules.map(\.userID) == [hasAccount ? old : getuid()])
        #expect(wizard.loaded?.ownerNotes.count == 1)
    }
}

private struct DiscardingVault: BackupVaulting {
    func saveCopy(lsbackup: Data, appState: Data, now: Date) throws -> URL { URL(fileURLWithPath: "/vault/copy.lsbackup") }
    func copies() -> [URL] { [] }
}
