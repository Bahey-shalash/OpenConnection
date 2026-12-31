import FileSystemPort
import Foundation
import PolicyCore
import PortsTestSupport
import SharedTestSupport
import Testing

@testable import SubscriptionUpdater

/// DIP-SUB-02: the store on the in-memory file system, where a corrupt file and a failing disk can be scripted.
struct SubscriptionStoreTests {
    private let directory = URL(fileURLWithPath: "/lists")
    private var recordsFile: URL { directory.appendingPathComponent("subscriptions.json") }
    private let fileSystem = InMemoryFileSystem()

    init() throws { try fileSystem.createDirectory(directory, mode: 0o700) }

    private func store() throws -> SubscriptionStore { try SubscriptionStore(directory: directory, fileSystem: fileSystem) }
    private func record(_ id: String) -> SubscriptionRecord {
        SubscriptionRecord(
            config: SubscriptionConfig(id: id, url: "https://lists.example.com/\(id).txt", kind: .blocklist, groupID: "g-\(id)", updateInterval: 3600),
            state: SubscriptionState())
    }
    private func rule(_ id: String) -> Rule {
        var rule = Rule(id: id, action: .deny, destination: Destination(.domain, "ads.example.com"))
        rule.groupID = "g1"
        return rule
    }

    @Test("a missing store is empty and a missing directory is refused")
    func missingStoreIsEmptyAndAMissingDirectoryIsRefused() throws {
        #expect(try store().load().count == 0)
        #expect(throws: (any Error).self) { try SubscriptionStore(directory: URL(fileURLWithPath: "/nowhere"), fileSystem: fileSystem) }
        fileSystem.seed(URL(fileURLWithPath: "/a-file"), Data())
        #expect(throws: (any Error).self) { try SubscriptionStore(directory: URL(fileURLWithPath: "/a-file"), fileSystem: fileSystem) }
    }

    @Test("a write creates the file owner-only and the last-good folder private")
    func writeCreatesTheFileOwnerOnlyAndTheLastGoodFolderPrivate() throws {
        let store = try store()
        try store.mutate { $0.append(record("a")) }
        try store.saveLastGood([rule("r")], id: "a")
        #expect(try fileSystem.attributes(recordsFile).mode == 0o600)
        #expect(try fileSystem.attributes(directory.appendingPathComponent("last-good")).mode == 0o700)
        #expect(try store.loadLastGood(id: "a")?.map(\.id) == ["r"])
        try store.removeLastGood(id: "a")
        try store.removeLastGood(id: "never-saved")
        #expect(try store.loadLastGood(id: "a") == nil)
    }

    /// Pins CC-SUB-04: one damaged file cannot block every list for good, and its bytes are kept.
    @Test(
        "a store that cannot be used is set aside with its bytes kept, and the store starts empty",
        arguments: ["{\"version\": 1, \"records\": [tru", "{\"version\": 2, \"records\": []}"])
    func unusableStoreIsSetAside(contents: String) throws {
        let garbage = Data(contents.utf8)
        fileSystem.seed(recordsFile, garbage)
        let store = try store()
        #expect(try store.load().isEmpty)
        #expect(try store.unreadableCopy() == "subscriptions.json.unreadable")
        #expect(try fileSystem.read(URL(fileURLWithPath: "/lists/subscriptions.json.unreadable")) == garbage)
    }

    @Test("adding a list works after a store was set aside, and ends the notice")
    func addingAListEndsTheNotice() throws {
        fileSystem.seed(recordsFile, Data("[".utf8))
        let store = try store()
        #expect(try store.unreadableCopy() != nil)
        try store.mutate { $0.append(record("a")) }
        #expect(try store.load().map(\.config.id) == ["a"])
        #expect(try store.unreadableCopy() == nil)
    }

    @Test("a second damaged store does not replace the first copy")
    func secondDamagedStoreKeepsTheFirstCopy() throws {
        fileSystem.seed(recordsFile, Data("first".utf8))
        let store = try store()
        _ = try store.load()
        fileSystem.seed(recordsFile, Data("second".utf8))
        #expect(try store.unreadableCopy() == "subscriptions.json.unreadable-2")
        #expect(try fileSystem.read(URL(fileURLWithPath: "/lists/subscriptions.json.unreadable")) == Data("first".utf8))
    }

    @Test("a damaged store that cannot be replaced on a full disk is still named once there is room")
    func damagedStoreOnAFullDiskIsStillNamedLater() throws {
        let damaged = Data("[".utf8)
        fileSystem.seed(recordsFile, damaged)
        let full = FileSystemError.io("no space left on device", code: 28)
        fileSystem.failNext(.replace, at: recordsFile, with: full)
        #expect(throws: full) { try store().load() }
        #expect(try store().load().isEmpty)
        #expect(try store().unreadableCopy() == "subscriptions.json.unreadable")
        #expect(try fileSystem.read(URL(fileURLWithPath: "/lists/subscriptions.json.unreadable")) == damaged)
    }

    @Test("a store that cannot be read is reported and neither moved nor replaced")
    func unreadableFileIsReported() throws {
        fileSystem.seed(recordsFile, Data("{}".utf8))
        let store = try store()
        fileSystem.failNext(.read, at: recordsFile, with: .io("input/output error", code: 5))
        #expect(throws: FileSystemError.io("input/output error", code: 5)) { try store.mutate { $0.append(record("a")) } }
        #expect(try fileSystem.read(recordsFile) == Data("{}".utf8))
    }

    @Test("a corrupt last-good file is reported")
    func corruptLastGoodFileIsReported() throws {
        let store = try store()
        try store.saveLastGood([rule("r")], id: "a")
        let file = try #require(fileSystem.paths.first { $0.hasPrefix("/lists/last-good/") })
        fileSystem.seed(URL(fileURLWithPath: file), Data("[".utf8))
        #expect(throws: (any Error).self) { try store.loadLastGood(id: "a") }
    }

    /// A write that fails (disk full, permission denied) or tears leaves the stored records as they were, and the error reaches the caller.
    @Test("a failing write keeps the old records and reports the error")
    func failingWriteKeepsTheOldRecordsAndReportsTheError() throws {
        let store = try store()
        try store.mutate { $0.append(record("a")) }
        let before = try fileSystem.read(recordsFile)

        fileSystem.failNext(.replace, at: recordsFile, with: .io("no space left on device", code: 28))
        #expect(throws: FileSystemError.io("no space left on device", code: 28)) { try store.mutate { $0.append(record("b")) } }
        #expect(try fileSystem.read(recordsFile) == before)

        fileSystem.tearNextReplace()
        #expect(throws: (any Error).self) { try store.mutate { $0.append(record("b")) } }
        #expect(try store.load().map(\.config.id) == ["a"])

        try store.mutate { $0.append(record("b")) }
        #expect(try store.load().map(\.config.id) == ["a", "b"], "the store works again once the disk does")
    }

    @Test("a failing last-good write is reported and leaves the old rules")
    func failingLastGoodWriteIsReportedAndLeavesTheOldRules() throws {
        let store = try store()
        try store.saveLastGood([rule("old")], id: "a")
        fileSystem.failNext(.replace, with: .permissionDenied("/lists/last-good"))
        #expect(throws: FileSystemError.permissionDenied("/lists/last-good")) { try store.saveLastGood([rule("new")], id: "a") }
        #expect(try store.loadLastGood(id: "a")?.map(\.id) == ["old"])
    }

    @Test("an unreadable store is an error, not an empty store")
    func unreadableStoreIsAnErrorNotAnEmptyStore() throws {
        let store = try store()
        try store.mutate { $0.append(record("a")) }
        fileSystem.failNext(.read, at: recordsFile, with: .permissionDenied(recordsFile.path))
        #expect(throws: FileSystemError.permissionDenied(recordsFile.path)) { try store.load() }
        #expect(try store.load().count == 1)
    }

    @Test("concurrent mutations are not lost")
    func concurrentMutationsAreNotLost() async throws {
        let store = try store()
        let records = (0..<20).map { record("list-\($0)") }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for record in records { group.addTask { try store.mutate { $0.append(record) } } }
            try await group.waitForAll()
        }
        #expect(try store.load().count == 20)
    }
}
