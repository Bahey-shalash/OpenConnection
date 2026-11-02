import FileSystemPort
import Foundation
import PolicyCore
import PortsTestSupport
import Testing
@testable import OpenConnectionKit

/// BUG-MDL-01: a configuration file that failed to decode started an empty store, and the first change wrote over it.
extension RuleStoreTests {
    private func keptCopies(in folder: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter {
            $0.lastPathComponent.hasPrefix("configuration.json.unreadable-")
        }
    }

    @Test("an unreadable file is moved aside and never overwritten")
    func unreadableFileIsMovedAsideAndNeverOverwritten() throws {
        let folder = try scratch.directory()
        let file = folder.appendingPathComponent("configuration.json")
        let original = Data(#"{"configuration": {"policy": "from a newer build"}}"#.utf8)
        try original.write(to: file)
        let store = makeStore(persistence: JSONFilePersistence(url: file))
        #expect(store.rules.isEmpty)
        #expect(store.repository.lastError != nil, "the user is told")
        #expect(!FileManager.default.fileExists(atPath: file.path), "nothing is at the old path to be replaced")
        let kept = try keptCopies(in: folder)
        #expect(kept.count == 1)
        #expect(try Data(contentsOf: kept[0]) == original)
        // Work carries on and saves to the normal path; the kept copy stays as it was.
        try store.add(domainRule(.deny, "new.example.com", id: "new"))
        #expect(try Data(contentsOf: kept[0]) == original)
        #expect(try JSONFilePersistence(url: file).load()?.configuration.policy.rules.map(\.id) == ["new"])
    }

    @Test("a file that cannot be moved aside is never written to")
    func fileThatCannotBeMovedAsideIsNeverWrittenTo() throws {
        let persistence = UnreadableThatCannotMove()
        let store = makeStore(persistence: persistence)
        #expect(store.repository.lastError != nil)
        try store.add(domainRule(.deny, "new.example.com", id: "new"))
        store.settings.alert.timeoutSeconds = 99
        #expect(persistence.saves.value == 0, "saving stays off while the unreadable file is still in place")
        #expect(store.rules.map(\.id) == ["new"], "the session itself still works")
    }

    @Test("a missing file is a first run with no error and nothing kept")
    func missingFileIsAFirstRunWithNoErrorAndNothingKept() throws {
        let folder = try scratch.directory()
        let file = folder.appendingPathComponent("configuration.json")
        let store = makeStore(persistence: JSONFilePersistence(url: file))
        #expect(store.repository.lastError == nil)
        #expect(store.rules.isEmpty)
        #expect(try keptCopies(in: folder).count == 0)
        try store.add(domainRule(id: "a"))
        #expect(try JSONFilePersistence(url: file).load()?.configuration.policy.rules.map(\.id) == ["a"])
    }

    @Test("a readable file loads as before")
    func readableFileLoadsAsBefore() throws {
        let folder = try scratch.directory()
        let file = folder.appendingPathComponent("configuration.json")
        let first = makeStore(persistence: JSONFilePersistence(url: file))
        try first.add(domainRule(id: "a"))
        let second = makeStore(persistence: JSONFilePersistence(url: file))
        #expect(second.rules.map(\.id) == ["a"])
        #expect(second.repository.lastError == nil)
        #expect(try keptCopies(in: folder).count == 0)
    }

    /// The configuration file goes through the file-system port, so a file that cannot be decoded or read fails the way any other file does.
    @Test("the configuration file fails like any other file")
    func configurationFileFailsLikeAnyOtherFile() throws {
        let fs = InMemoryFileSystem()
        let url = URL(fileURLWithPath: "/state").appendingPathComponent("configuration.json")
        fs.seed(url, Data("{".utf8))
        let store = makeStore(persistence: JSONFilePersistence(url: url, fileSystem: fs))
        #expect(store.repository.lastError != nil, "a file that cannot be decoded is reported")
        #expect(!fs.exists(url))
        #expect(fs.paths.filter { $0.contains("configuration.json.unreadable-") }.count == 1)
        try store.add(domainRule(.allow, "example.com", id: "a"))
        #expect(try JSONFilePersistence(url: url, fileSystem: fs).load()?.configuration.policy.rules.map(\.id) == ["a"])
        #expect(try fs.attributes(url).mode == 0o600)

        fs.failNext(.read, at: url, with: .permissionDenied(url.path))
        #expect(throws: FileSystemError.permissionDenied(url.path)) { try JSONFilePersistence(url: url, fileSystem: fs).load() }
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
