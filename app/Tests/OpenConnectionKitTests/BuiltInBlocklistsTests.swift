import PolicyCore
@testable import OpenConnectionKit
import Foundation
import Testing

/// The lists the app ships: they parse cleanly, install once with their default state, and a profile can let one through.
@MainActor struct BuiltInBlocklistsTests {
    /// The repository's shipped lists (the app bundle carries the same folder).
    private var listsFolder: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("blocklists")
    }

    @Test("a shipped list parses without rejected lines", arguments: BuiltInBlocklists.catalogue)
    func shippedListParsesWithoutRejectedLines(item: BuiltInBlocklist) throws {
        let parsed = try BlocklistParser.parse(try BuiltInBlocklists.data(for: item, in: listsFolder))
        #expect(parsed.rejectedLineNumbers.isEmpty, "\(item.id): lines \(parsed.rejectedLineNumbers)")
        #expect(!parsed.domains.isEmpty, "\(item.id)")
    }

    @Test("installing adds each list once with its default and a refresh keeps the choice")
    func installingAddsEachListOnceWithItsDefaultAndRefreshKeepsTheChoice() throws {
        let store = makeStore()
        #expect(try store.installMissingBuiltInBlocklists(from: listsFolder) == BuiltInBlocklists.catalogue.count)
        #expect(try store.installMissingBuiltInBlocklists(from: listsFolder) == 0)
        let apple = try #require(store.repository.builtInGroup("apple"))
        let google = try #require(store.repository.builtInGroup("google"))
        #expect(apple.enabled, "Apple analytics is blocked from the start")
        #expect(google.enabled)
        #expect(store.repository.groupMetadata[google.id]?.kind == .builtIn)
        try store.repository.setGroupEnabled(false, groupID: google.id)
        _ = try store.repository.installBuiltIn(try #require(BuiltInBlocklists.catalogue.first { $0.id == "google" }), from: listsFolder)
        #expect(store.repository.builtInGroup("google")?.enabled == false, "a refresh keeps the person's choice")
        #expect(!store.rules(inGroup: google.id).isEmpty)
    }

    /// Seen on a Mac whose language was changed after the installation.
    @Test("a shipped list is shown without its prefix, in whatever language it was installed, and a list of the person whole")
    func shippedListsAreShownWithoutTheirPrefix() throws {
        let store = makeStore()
        try store.installMissingBuiltInBlocklists(from: listsFolder)
        let google = try #require(store.repository.builtInGroup("google"))
        #expect(store.repository.shortName(ofBlocklist: google.id) == "Google Telemetry")
        try store.repository.renameGroup(google.id, name: "Telemetrie · Google-Telemetrie", details: "")
        #expect(store.repository.shortName(ofBlocklist: google.id) == "Google-Telemetrie")
        let mine = try store.repository.addGroup(name: "Ads · Home", isBlocklist: true)
        #expect(store.repository.shortName(ofBlocklist: mine.id) == "Ads · Home")
    }

    @Test("a list the app brought speaks the app's language, and one of the person keeps its words", .shippedCatalogue("de"))
    func shippedListsSpeakTheAppsLanguage() throws {
        let repository = makeStore().repository
        func list(_ name: String, _ details: String, builtIn: String? = nil) throws -> String {
            let id = try repository.addGroup(name: name, details: details, isBlocklist: true).id
            repository.updateGroupMetadata(id) { $0.builtInID = builtIn }
            return id
        }
        for item in BuiltInBlocklists.catalogue {
            // As an installation in English left it.
            let id = try list("Telemetry · " + item.name, item.summary, builtIn: item.id)
            #expect(repository.groupName(id) == tr("Telemetry") + " · " + tr(item.name))
            #expect(repository.shownGroupNames[id] == repository.groupName(id))
            #expect(repository.shortName(ofBlocklist: id) == tr(item.name))
            #expect(tr(item.summary) != item.summary)
            #expect(BuiltInBlocklists.shownDetails(repository.groupMetadata[id]) == tr(item.summary))
            #expect(repository.groupMetadata[id]?.name == "Telemetry · " + item.name, "what is stored stays as it is, for backups")
        }
        let mine = try list("Crash Reporting", "Google Analytics, Firebase logging and Crashlytics.")
        #expect(repository.groupName(mine) == "Crash Reporting")
        #expect(BuiltInBlocklists.shownDetails(repository.groupMetadata[mine]) == "Google Analytics, Firebase logging and Crashlytics.")
        let renamed = try list("My trackers", "Mine.", builtIn: "google")
        #expect(repository.groupName(renamed) == "My trackers" && BuiltInBlocklists.shownDetails(repository.groupMetadata[renamed]) == "Mine.")
    }

    @Test("a list installed by an earlier version shows today's summary", .shippedCatalogue("de"))
    func listsOfAnEarlierVersionShowTodaysSummary() throws {
        let apps = try #require(BuiltInBlocklists.catalogue.first { $0.id == "apps" })
        #expect(!apps.earlierSummaries.isEmpty)
        for earlier in apps.earlierSummaries {
            let repository = makeStore().repository
            let id = try repository.addGroup(name: "Telemetry · " + apps.name, details: earlier, isBlocklist: true).id
            repository.updateGroupMetadata(id) { $0.builtInID = apps.id }
            #expect(BuiltInBlocklists.shownDetails(repository.groupMetadata[id]) == tr(apps.summary))
        }
    }

    @Test("a newer shipped file reaches an installed list and leaves the person's choices as they are")
    func newerShippedFileReachesAnInstalledList() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let item = BuiltInBlocklists.catalogue[0]
        func ship(_ names: String) throws { try Data(names.utf8).write(to: folder.appendingPathComponent(item.id + ".txt")) }
        let store = makeStore()
        try ship("a.example\nb.example\nc.example\n")
        let group = try store.repository.installBuiltIn(item, from: folder)
        func entry(_ name: String) -> Rule? { store.rules(inGroup: group.id).first { $0.destination?.value == name } }
        try store.repository.setEnabled(false, ruleIDs: [try #require(entry("b.example")).id])
        try store.delete(ruleIDs: [try #require(entry("c.example")).id])
        try store.repository.setGroupEnabled(false, groupID: group.id)
        try ship("b.example\nc.example\nd.example\n")
        try store.repository.refreshBuiltInBlocklists(from: folder)
        #expect(store.rules(inGroup: group.id).compactMap { $0.destination?.value }.sorted() == ["b.example", "d.example"])
        #expect(entry("b.example")?.enabled == false)
        #expect(store.repository.builtInGroup(item.id)?.enabled == false)
        // A list installed before the app noted what its file held: what is missing is added, nothing goes.
        store.repository.updateGroupMetadata(group.id) { $0.shippedNames = nil }
        try ship("d.example\ne.example\n")
        try store.repository.refreshBuiltInBlocklists(from: folder)
        #expect(store.rules(inGroup: group.id).compactMap { $0.destination?.value }.sorted() == ["b.example", "d.example", "e.example"])
        // An older copy of the app leaves what a newer one brought.
        try ship("b.example\n")
        try store.repository.refreshBuiltInBlocklists(from: folder, build: BuiltInBlocklists.bundledBuild - 1)
        #expect(store.rules(inGroup: group.id).count == 3)
        // Nothing is written while the files say what they said, and the lock holds a change back.
        try ship("d.example\ne.example\n")
        store.editingLocked = true
        try store.repository.refreshBuiltInBlocklists(from: folder)
        try ship("f.example\n")
        #expect(throws: StoreError.locked) { try store.repository.refreshBuiltInBlocklists(from: folder) }
    }

    @Test("a later start brings the installed lists up to the files of the app")
    func aLaterStartBringsTheInstalledListsUpToTheFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.copyItem(at: listsFolder, to: folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        graph.lifecycle.installBuiltInBlocklistsOnce(from: folder)
        let id = try #require(graph.store.repository.builtInGroup("google")).id
        let file = folder.appendingPathComponent("google.txt")
        try Data((try String(contentsOf: file, encoding: .utf8) + "\nnew-collector.example\n").utf8).write(to: file)
        graph.lifecycle.installBuiltInBlocklistsOnce(from: folder)
        #expect(graph.store.rules(inGroup: id).contains { $0.destination?.value == "new-collector.example" })
        #expect(graph.controls.notice == nil)
    }

    @Test("a profile can let a blocklist through")
    func profileCanLetABlocklistThrough() throws {
        let store = makeStore()
        try store.installMissingBuiltInBlocklists(from: listsFolder)
        let ms = try #require(store.repository.builtInGroup("microsoft"))
        let work = Profile(id: "work", name: "Work", mode: .silentAllow)
        try store.addProfile(work)
        try store.repository.setGroup(ms.id, disabled: true, inProfile: work.id)
        #expect(store.repository.group(ms.id, appliesIn: nil))
        #expect(!store.repository.group(ms.id, appliesIn: work.id))
        let rule = try #require(store.rules(inGroup: ms.id).first)
        #expect(store.isActive(rule))
        store.activeProfileID = work.id
        #expect(!store.isActive(rule), "inactive while the Work profile is active")
        try store.repository.setGroup(ms.id, disabled: false, inProfile: work.id)
        #expect(store.isActive(rule))
    }
}
