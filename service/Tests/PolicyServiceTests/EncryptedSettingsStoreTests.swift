import XCTest
import Foundation
import PolicyCore
@testable import PolicyService
import PolicyWire

/// How `EncryptedSettingsStore` puts a file on disk (invariants.md D03, BUG-SVC-07).
final class EncryptedSettingsStoreTests: XCTestCase {
    private let keys = StaticKeys()

    private func mode(_ url: URL) throws -> Int {
        try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber).intValue & 0o777
    }
    private func leftovers(_ directory: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasSuffix(".tmp") }
    }

    /// D03: with a umask that would leave a new file world-readable, the temporary file already has mode 0600 before it takes the
    /// file's name, and so does the file the store saves.
    func testAFreshFileIsNeverWiderThan0600() async throws {
        let previous = umask(0)
        defer { umask(previous) }
        let directory = try makeTestDirectory()
        let url = directory.appendingPathComponent("settings.enc")
        var seen: Int?
        try EncryptedSettingsStore.writePrivately(Data("{}".utf8), to: url) { temporary in
            seen = try self.mode(temporary)
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "the temporary file is written before it takes the name")
        }
        XCTAssertEqual(seen, 0o600)
        XCTAssertEqual(try mode(url), 0o600)
        let store = EncryptedSettingsStore(url: directory.appendingPathComponent("store.enc"), keys: keys, keyIdentifier: "k1")
        _ = try await store.save(Data("{}".utf8), expectedRevision: nil)
        XCTAssertEqual(try mode(directory.appendingPathComponent("store.enc")), 0o600)
        _ = try await store.rekey(to: "k2", expectedRevision: 1)
        XCTAssertEqual(try mode(directory.appendingPathComponent("store.enc")), 0o600)
        XCTAssertEqual(try leftovers(directory), [])
    }

    /// BUG-SVC-07: a write that fails leaves the old file, so the revision on disk is the one the caller still holds, and nothing
    /// after the rename can fail.
    func testAFailedWriteLeavesTheOldFileAndItsRevision() async throws {
        let directory = try makeTestDirectory()
        let url = directory.appendingPathComponent("settings.enc")
        let store = EncryptedSettingsStore(url: url, keys: keys, keyIdentifier: "k1")
        _ = try await store.save(Data(#"{"a":1}"#.utf8), expectedRevision: nil)
        struct Injected: Error {}
        XCTAssertThrowsError(try EncryptedSettingsStore.writePrivately(Data("other".utf8), to: url) { _ in throw Injected() })
        let loaded = try await store.load()
        XCTAssertEqual(loaded?.revision, 1)
        XCTAssertEqual(loaded?.data, Data(#"{"a":1}"#.utf8))
        XCTAssertEqual(try leftovers(directory), [])
        let next = try await store.save(Data(#"{"a":2}"#.utf8), expectedRevision: 1)
        XCTAssertEqual(next, 2)
    }
}
