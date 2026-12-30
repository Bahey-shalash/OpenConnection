import Foundation
import PolicyCore
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// The note one copy of the app leaves for the next.
struct RenewalNoteFileTests {
    private let files = InMemoryFileSystem()
    private var file: RenewalNoteFile { RenewalNoteFile(url: URL(fileURLWithPath: "/oc-test/renewal.json"), fileSystem: files) }

    @Test("the note is private, arrives whole and is gone once read")
    func theNoteIsPrivateArrivesWholeAndIsGoneOnceRead() throws {
        var note = RenewalNote(process: 100, footprint: 115 << 20, connectionsSeenUntil: Date(timeIntervalSince1970: 1_800_000_000))
        note.reportedLists = ["list"]
        note.networkDecidedLater = NetworkMatch(wifiSSID: "Library")
        note.expiredRules = [domainRule(id: "expired")]
        note.pages.location = MainLocation(start: .rules(.profile(nil), search: "curl"))
        note.pages.map.search = "example"
        try file.write(note)
        #expect(try files.attributes(file.url).mode & 0o777 == 0o600)
        #expect(file.take(from: 100) == note)
        #expect(!files.exists(file.url))
    }

    @Test("a note of another process, or one that cannot be read, is thrown away")
    func aStrangeNoteIsThrownAway() throws {
        try file.write(RenewalNote(process: 99, footprint: 1))
        #expect(file.take(from: 100) == nil)
        #expect(!files.exists(file.url))
        files.seed(file.url, Data("{\"process\":100}".utf8))
        #expect(file.take(from: 100) == nil)
        #expect(!files.exists(file.url))
    }
}
