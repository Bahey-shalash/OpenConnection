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

    @Test("no suggested list points to HaGeZi's old folder, which now answers 404")
    func noSuggestedListPointsToHaGeZisOldFolder() throws {
        for list in BuiltInBlocklists.suggestedSubscriptions {
            let url = try #require(URL(string: list.url), "\(list.id)")
            #expect(url.scheme == "https" && !url.path.contains("/dns-blocklists/main/domains/"), "\(list.id)")
        }
    }

    @Test("installing adds each list once with its default and a refresh keeps the choice")
    func installingAddsEachListOnceWithItsDefaultAndRefreshKeepsTheChoice() throws {
        let store = makeStore()
        #expect(try store.installMissingBuiltInBlocklists(from: listsFolder) == BuiltInBlocklists.catalogue.count)
        #expect(try store.installMissingBuiltInBlocklists(from: listsFolder) == 0)
        let apple = try #require(store.repository.builtInGroup("apple"))
        let google = try #require(store.repository.builtInGroup("google"))
        #expect(!apple.enabled, "Apple analytics starts switched off")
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
