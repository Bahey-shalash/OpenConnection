import Foundation
import PolicyCore
import PolicyWire
import SharedTestSupport
import Testing

@testable import PolicyService

/// How `EncryptedSettingsStore` puts a file on disk (invariants.md D03, BUG-SVC-07).
///
/// Serialized: the first test sets the process-wide `umask` and restores it in `defer`, so no test of the suite may run beside it.
@Suite(.serialized)
struct EncryptedSettingsStoreTests {
    private let scratch = ScratchFolder("service")
    private let keys = StaticKeys()

    private func mode(_ url: URL) throws -> Int {
        try #require(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber).intValue & 0o777
    }

    private func leftovers(_ directory: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasSuffix(".tmp") }
    }

    /// D03: with a umask that would leave a new file world-readable, the temporary file already has mode 0600 before it takes the
    /// file's name, and so does the file the store saves.
    @Test("a fresh file is never wider than 0600")
    func aFreshFileIsNeverWiderThan0600() async throws {
        let previous = umask(0)
        defer { umask(previous) }
        let directory = try scratch.privateDirectory()
        let url = directory.appendingPathComponent("settings.enc")
        var seen: Int?
        try PrivateFile.write(Data("{}".utf8), to: url) { temporary in
            seen = try self.mode(temporary)
            #expect(!(FileManager.default.fileExists(atPath: url.path)), "the temporary file is written before it takes the name")
        }
        #expect(seen == 0o600)
        #expect(try mode(url) == 0o600)
        let store = EncryptedSettingsStore(url: directory.appendingPathComponent("store.enc"), keys: keys, keyIdentifier: "k1")
        _ = try await store.save(Data("{}".utf8), expectedRevision: nil)
        #expect(try mode(directory.appendingPathComponent("store.enc")) == 0o600)
        _ = try await store.rekey(to: "k2", expectedRevision: 1)
        #expect(try mode(directory.appendingPathComponent("store.enc")) == 0o600)
        #expect(try leftovers(directory) == [])
    }

    /// BUG-SVC-07: a write that fails leaves the old file, so the revision on disk is the one the caller still holds, and nothing
    /// after the rename can fail.
    @Test("a failed write leaves the old file and its revision")
    func aFailedWriteLeavesTheOldFileAndItsRevision() async throws {
        let directory = try scratch.privateDirectory()
        let url = directory.appendingPathComponent("settings.enc")
        let store = EncryptedSettingsStore(url: url, keys: keys, keyIdentifier: "k1")
        _ = try await store.save(Data(#"{"a":1}"#.utf8), expectedRevision: nil)
        struct Injected: Error {}
        #expect(throws: (any Error).self) { try PrivateFile.write(Data("other".utf8), to: url) { _ in throw Injected() } }
        let loaded = try await store.load()
        #expect(loaded?.revision == 1)
        #expect(loaded?.data == Data(#"{"a":1}"#.utf8))
        #expect(try leftovers(directory) == [])
        let next = try await store.save(Data(#"{"a":2}"#.utf8), expectedRevision: 1)
        #expect(next == 2)
    }

    @Test("settings of the largest size that is saved can be read and changed again")
    func theLargestSettingsCanBeReadAgain() async throws {
        let url = try scratch.privateDirectory().appendingPathComponent("settings.enc")
        let store = EncryptedSettingsStore(url: url, keys: keys, keyIdentifier: "k1", maximumBytes: 50_000)
        let largest = Data(repeating: 7, count: 50_000)
        try await store.save(largest, expectedRevision: nil)
        #expect(try await store.load()?.data == largest)
        #expect(try await store.save(Data("{}".utf8), expectedRevision: 1) == 2)
    }

    /// A folder that cannot be searched makes every check of the file fail. That is not "no file yet": a save would start over at revision 1.
    @Test("a file that cannot be checked is an error, not an empty store")
    func aFileThatCannotBeCheckedIsAnError() async throws {
        let directory = try scratch.privateDirectory()
        let store = EncryptedSettingsStore(url: directory.appendingPathComponent("settings.enc"), keys: keys, keyIdentifier: "k1")
        #expect(try await store.load() == nil)
        try await store.save(Data("{}".utf8), expectedRevision: nil)
        #expect(chmod(directory.path, 0) == 0)
        defer { chmod(directory.path, 0o700) }
        await #expect(throws: POSIXError.self) { try await store.load() }
        await #expect(throws: POSIXError.self) { try await store.save(Data("{}".utf8), expectedRevision: nil) }
    }

    @Test("damaged settings give way to the ones before the last change, and a new key leaves no copy under the old one")
    func damagedSettingsGiveWay() async throws {
        let url = try scratch.privateDirectory().appendingPathComponent("settings.enc")
        let store = EncryptedSettingsStore(url: url, keys: keys, keyIdentifier: "k1")
        _ = try await store.save(Data(#"{"a":1}"#.utf8), expectedRevision: nil)
        _ = try await store.save(Data(#"{"a":2}"#.utf8), expectedRevision: 1)
        try Data("half".utf8).write(to: url)
        await #expect(throws: (any Error).self) { try await store.load() }
        let whole = try #require(try await store.loadOrRestore())
        #expect(!whole.restored && whole.revision == 2 && whole.data == Data(#"{"a":2}"#.utf8), "its copy loses nothing")
        let copy = url.appendingPathExtension("copy")
        for file in [url, copy] { try Data("half".utf8).write(to: file) }
        let found = try #require(try await store.loadOrRestore())
        #expect(found.restored && found.revision == 1 && found.data == Data(#"{"a":1}"#.utf8))
        #expect(try await store.save(Data(#"{"a":3}"#.utf8), expectedRevision: 1) == 2)
        _ = try await store.rekey(to: "k2", expectedRevision: 2)
        #expect(!FileManager.default.fileExists(atPath: url.appendingPathExtension("previous").path))
        #expect(try Data(contentsOf: copy) == Data(contentsOf: url))
    }
}
