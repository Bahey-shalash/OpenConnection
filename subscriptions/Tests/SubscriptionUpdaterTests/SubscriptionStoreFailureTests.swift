import FileSystemPort
import PolicyCore
import PortsTestSupport
import XCTest

@testable import SubscriptionUpdater

/// DIP-SUB-02: the store on the in-memory file system, where a corrupt file and a failing disk can be scripted.
final class SubscriptionStoreFailureTests: XCTestCase {
    private let directory = URL(fileURLWithPath: "/lists")
    private var recordsFile: URL { directory.appendingPathComponent("subscriptions.json") }
    private let fileSystem = InMemoryFileSystem()

    override func setUpWithError() throws { try fileSystem.createDirectory(directory, mode: 0o700) }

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

    func testAMissingStoreIsEmptyAndAMissingDirectoryIsRefused() throws {
        XCTAssertEqual(try store().load().count, 0)
        XCTAssertThrowsError(try SubscriptionStore(directory: URL(fileURLWithPath: "/nowhere"), fileSystem: fileSystem))
        fileSystem.seed(URL(fileURLWithPath: "/a-file"), Data())
        XCTAssertThrowsError(try SubscriptionStore(directory: URL(fileURLWithPath: "/a-file"), fileSystem: fileSystem))
    }

    func testAWriteCreatesTheFileOwnerOnlyAndTheLastGoodFolderPrivate() throws {
        let store = try store()
        try store.mutate { $0.append(record("a")) }
        try store.saveLastGood([rule("r")], id: "a")
        XCTAssertEqual(try fileSystem.attributes(recordsFile).mode, 0o600)
        XCTAssertEqual(try fileSystem.attributes(directory.appendingPathComponent("last-good")).mode, 0o700)
        XCTAssertEqual(try store.loadLastGood(id: "a")?.map(\.id), ["r"])
        try store.removeLastGood(id: "a")
        try store.removeLastGood(id: "never-saved")
        XCTAssertNil(try store.loadLastGood(id: "a"))
    }

    /// A store file that cannot be decoded is reported on every read and is never replaced: the body of `mutate` does not run, so
    /// the user's lists are not overwritten by an empty set.
    func testACorruptStoreIsReportedAndNeverOverwritten() throws {
        let garbage = Data("{\"version\": 1, \"records\": [tru".utf8)
        fileSystem.seed(recordsFile, garbage)
        let store = try store()
        XCTAssertThrowsError(try store.load()) { XCTAssertTrue($0 is DecodingError, "\($0)") }
        var ran = false
        XCTAssertThrowsError(try store.mutate { _ in ran = true })
        XCTAssertFalse(ran)
        XCTAssertEqual(try fileSystem.read(recordsFile), garbage)
    }

    func testAStoreOfAnotherVersionIsRefusedAndKept() throws {
        let future = Data("{\"version\": 2, \"records\": []}".utf8)
        fileSystem.seed(recordsFile, future)
        let store = try store()
        XCTAssertThrowsError(try store.load()) { XCTAssertTrue("\($0)".contains("Unsupported online list store version 2"), "\($0)") }
        XCTAssertThrowsError(try store.mutate { $0.append(record("a")) })
        XCTAssertEqual(try fileSystem.read(recordsFile), future)
    }

    func testACorruptLastGoodFileIsReported() throws {
        let store = try store()
        try store.saveLastGood([rule("r")], id: "a")
        let file = try XCTUnwrap(fileSystem.paths.first { $0.hasPrefix("/lists/last-good/") })
        fileSystem.seed(URL(fileURLWithPath: file), Data("[".utf8))
        XCTAssertThrowsError(try store.loadLastGood(id: "a"))
    }

    /// A write that fails (disk full, permission denied) or tears leaves the stored records as they were, and the error reaches the caller.
    func testAFailingWriteKeepsTheOldRecordsAndReportsTheError() throws {
        let store = try store()
        try store.mutate { $0.append(record("a")) }
        let before = try fileSystem.read(recordsFile)

        fileSystem.failNext(.replace, at: recordsFile, with: .io("no space left on device", code: 28))
        XCTAssertThrowsError(try store.mutate { $0.append(record("b")) }) { XCTAssertEqual($0 as? FileSystemError, .io("no space left on device", code: 28)) }
        XCTAssertEqual(try fileSystem.read(recordsFile), before)

        fileSystem.tearNextReplace()
        XCTAssertThrowsError(try store.mutate { $0.append(record("b")) })
        XCTAssertEqual(try store.load().map(\.config.id), ["a"])

        try store.mutate { $0.append(record("b")) }
        XCTAssertEqual(try store.load().map(\.config.id), ["a", "b"], "the store works again once the disk does")
    }

    func testAFailingLastGoodWriteIsReportedAndLeavesTheOldRules() throws {
        let store = try store()
        try store.saveLastGood([rule("old")], id: "a")
        fileSystem.failNext(.replace, with: .permissionDenied("/lists/last-good"))
        XCTAssertThrowsError(try store.saveLastGood([rule("new")], id: "a")) { XCTAssertEqual($0 as? FileSystemError, .permissionDenied("/lists/last-good")) }
        XCTAssertEqual(try store.loadLastGood(id: "a")?.map(\.id), ["old"])
    }

    func testAnUnreadableStoreIsAnErrorNotAnEmptyStore() throws {
        let store = try store()
        try store.mutate { $0.append(record("a")) }
        fileSystem.failNext(.read, at: recordsFile, with: .permissionDenied(recordsFile.path))
        XCTAssertThrowsError(try store.load()) { XCTAssertEqual($0 as? FileSystemError, .permissionDenied(recordsFile.path)) }
        XCTAssertEqual(try store.load().count, 1)
    }

    func testConcurrentMutationsAreNotLost() async throws {
        let store = try store()
        let records = (0..<20).map { record("list-\($0)") }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for record in records { group.addTask { try store.mutate { $0.append(record) } } }
            try await group.waitForAll()
        }
        XCTAssertEqual(try store.load().count, 20)
    }
}
