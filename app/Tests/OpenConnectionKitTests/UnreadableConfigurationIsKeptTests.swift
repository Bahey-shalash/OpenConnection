import XCTest
import PolicyCore
@testable import OpenConnectionKit

/// BUG-MDL-01: a configuration file that failed to decode started an empty store, and the first change wrote over it.
@MainActor final class UnreadableConfigurationIsKeptTests: XCTestCase {
    private var folder: URL!
    private var file: URL { folder.appendingPathComponent("configuration.json") }
    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("oc-unreadable-config-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }
    private func keptCopies() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter {
            $0.lastPathComponent.hasPrefix("configuration.json.unreadable-")
        }
    }

    func testAnUnreadableFileIsMovedAsideAndNeverOverwritten() throws {
        let original = Data(#"{"configuration": {"policy": "from a newer build"}}"#.utf8)
        try original.write(to: file)
        let store = makeStore(persistence: JSONFilePersistence(url: file))
        XCTAssertTrue(store.rules.isEmpty)
        XCTAssertNotNil(store.repository.lastError, "the user is told")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "nothing is at the old path to be replaced")
        let kept = try keptCopies()
        XCTAssertEqual(kept.count, 1)
        XCTAssertEqual(try Data(contentsOf: kept[0]), original)
        // Work carries on and saves to the normal path; the kept copy stays as it was.
        try store.add(domainRule(.deny, "new.example.com", id: "new"))
        XCTAssertEqual(try Data(contentsOf: kept[0]), original)
        XCTAssertEqual(try JSONFilePersistence(url: file).load()?.configuration.policy.rules.map(\.id), ["new"])
    }
    func testAFileThatCannotBeMovedAsideIsNeverWrittenTo() throws {
        let persistence = UnreadableThatCannotMove()
        let store = makeStore(persistence: persistence)
        XCTAssertNotNil(store.repository.lastError)
        try store.add(domainRule(.deny, "new.example.com", id: "new"))
        store.settings.alert.timeoutSeconds = 99
        XCTAssertEqual(persistence.saves.value, 0, "saving stays off while the unreadable file is still in place")
        XCTAssertEqual(store.rules.map(\.id), ["new"], "the session itself still works")
    }
    func testAMissingFileIsAFirstRunWithNoErrorAndNothingKept() throws {
        let store = makeStore(persistence: JSONFilePersistence(url: file))
        XCTAssertNil(store.repository.lastError)
        XCTAssertTrue(store.rules.isEmpty)
        XCTAssertEqual(try keptCopies().count, 0)
        try store.add(domainRule(id: "a"))
        XCTAssertEqual(try JSONFilePersistence(url: file).load()?.configuration.policy.rules.map(\.id), ["a"])
    }
    func testAReadableFileLoadsAsBefore() throws {
        let first = makeStore(persistence: JSONFilePersistence(url: file))
        try first.add(domainRule(id: "a"))
        let second = makeStore(persistence: JSONFilePersistence(url: file))
        XCTAssertEqual(second.rules.map(\.id), ["a"])
        XCTAssertNil(second.repository.lastError)
        XCTAssertEqual(try keptCopies().count, 0)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }
}
/// A storage whose load fails and which cannot move the file (the default: no `setAsideUnreadable`).
private struct UnreadableThatCannotMove: ConfigurationPersisting {
    let saves = Counter()
    func load() throws -> PersistedState? { throw StoreError.invalid("damaged") }
    func save(_ state: PersistedState) throws { saves.increment() }
}
