import CryptoKit
import XCTest

@testable import ConnectionHistory

/// invariants.md D03 for the history archive: a freshly written file is never wider than 0600, not even briefly.
final class EncryptedHistoryFileModeTests: XCTestCase {
    private static func mode(_ url: URL) throws -> Int {
        (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }
    private func mode(_ url: URL) throws -> Int { try Self.mode(url) }
    private final class Seen: @unchecked Sendable { var modes: [Int] = [] }

    func testTheTemporaryFileIsPrivateBeforeItReplacesTheArchive() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("history-mode-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("history.enc")
        let key = SymmetricKey(data: Data(repeating: 0x01, count: 32))
        let store = try ConnectionHistoryStore()
        // The widest umask: whatever mode the file is created with is the mode it has.
        let previous = umask(0)
        defer { umask(previous) }
        let seen = Seen()
        try await store.saveEncrypted(
            to: url, using: key,
            beforeRename: { temporary in
                seen.modes.append(try Self.mode(temporary))
                XCTAssertNotEqual(temporary, url)
            })
        XCTAssertEqual(seen.modes, [0o600])
        XCTAssertEqual(try mode(url), 0o600)
        // Nothing but the archive is left behind.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["history.enc"])
    }

    func testAFailedWriteLeavesNoTemporaryFile() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("history-mode-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("history.enc")
        let key = SymmetricKey(data: Data(repeating: 0x01, count: 32))
        let store = try ConnectionHistoryStore()
        struct Refused: Error {}
        do {
            try await store.saveEncrypted(to: url, using: key, beforeRename: { _ in throw Refused() })
            XCTFail("the save was meant to fail")
        } catch is Refused {}
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
        // A failed save is not remembered as saved.
        try await store.saveEncrypted(to: url, using: key)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }
}
