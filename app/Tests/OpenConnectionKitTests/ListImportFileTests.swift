import Clocks
import Foundation
import PortsTestSupport
import SharedTestSupport
import Testing

@testable import OpenConnectionKit

/// A list made of a file that was picked or dropped, and how the person's own list is named.
@MainActor struct ListImportFileTests {
    let scratch = ScratchFolder("list-import")

    @Test("a dropped file becomes a list that can be taken back, and says how many sites came in")
    func importsAFile() throws {
        let store = makeStore()
        let history = ChangeHistory(repository: store.repository, clock: ManualClock())
        let file = scratch.url.appendingPathComponent("trackers.txt")
        try FileManager.default.createDirectory(at: scratch.url, withIntermediateDirectories: true)
        try Data("ads.example.net\n".utf8).write(to: file)
        let result = try store.repository.importListFile(file, history: history)
        #expect(store.groupName(result.groupID) == "trackers")
        #expect(result.notice == ImportNotice.text(imported: 1, rejected: 0))
        history.undo()
        #expect(store.blocklists.isEmpty)
    }

    @Test("the person's own list shows as Sites You Blocked and is stored under its old name")
    func ownListHasOneName() throws {
        let store = makeStore()
        try store.repository.blockSite("ads.example.net")
        let list = try #require(store.blocklists.first)
        #expect(store.groupName(list.id) == "Sites You Blocked")
        #expect(store.repository.shownGroupNames[list.id] == "Sites You Blocked")
        #expect(store.repository.groupMetadata[list.id]?.name == "My Blocklist")
    }
}
