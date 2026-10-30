import CryptoKit
import FileSystemPort
import PortsTestSupport
import XCTest
import PolicyWire

@testable import ConnectionHistory

/// invariants.md D03 for the history archive: a freshly written file is never wider than 0600, not even briefly. The save goes through
/// `FileSystem.replace`, whose contract (ports) pins that the new file has the requested mode from its first instant.
final class EncryptedHistoryFileModeTests: XCTestCase {
    private let url = URL(fileURLWithPath: "/history/history.enc")
    private let key = SymmetricKey(data: Data(repeating: 0x01, count: 32))

    private func memory() throws -> InMemoryFileSystem {
        let files = InMemoryFileSystem()
        try files.createDirectory(url.deletingLastPathComponent(), mode: 0o700)
        return files
    }

    func testTheArchiveIsWrittenPrivateAndNothingElseIsLeftBehind() async throws {
        let files = try memory()
        let store = try ConnectionHistoryStore(clock: ManualClock(), fileSystem: files)
        try await store.saveEncrypted(to: url, using: key)
        XCTAssertEqual(try files.attributes(url).mode, 0o600)
        XCTAssertEqual(try files.list(url.deletingLastPathComponent()).map(\.lastPathComponent), ["history.enc"])
    }

    /// The same through the live adapter, under the widest umask: whatever mode the file is created with is the mode it has.
    func testTheLiveFileIsPrivateEvenUnderAnOpenUmask() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("history-mode-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let previous = umask(0)
        defer { umask(previous) }
        let file = directory.appendingPathComponent("history.enc")
        try await ConnectionHistoryStore().saveEncrypted(to: file, using: key)
        XCTAssertEqual(try LiveFileSystem().attributes(file).mode, 0o600)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["history.enc"])
    }

    func testAFailedWriteLeavesNoTemporaryFileAndIsNotRememberedAsSaved() async throws {
        let files = try memory()
        let store = try ConnectionHistoryStore(clock: ManualClock(), fileSystem: files)
        files.failNext(.replace, at: url)
        do {
            try await store.saveEncrypted(to: url, using: key)
            XCTFail("the save was meant to fail")
        } catch is FileSystemError {}
        XCTAssertEqual(try files.list(url.deletingLastPathComponent()), [])
        // A failed save is not remembered as saved.
        try await store.saveEncrypted(to: url, using: key)
        XCTAssertTrue(files.exists(url))
    }

    /// A write torn before the rename leaves the archive that was there, readable and unchanged.
    func testATornSaveKeepsThePreviousArchive() async throws {
        let files = try memory()
        let store = try ConnectionHistoryStore(clock: ManualClock(), fileSystem: files)
        try await store.saveEncrypted(to: url, using: key)
        let first = try files.read(url)
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        try await store.open(
            ConnectionDescriptor(
                flowID: "f", userID: 501, processInstanceID: "p", executablePath: "/x", remoteAddress: "203.0.113.1", startedAt: at, historicalVerdict: .allowed
            ), now: at)
        files.tearNextReplace()
        do {
            try await store.saveEncrypted(to: url, using: key)
            XCTFail("the save was meant to fail")
        } catch is FileSystemError {}
        XCTAssertEqual(try files.read(url), first)
        XCTAssertNoThrow(try ConnectionHistoryStore.loadEncrypted(from: url, using: key, fileSystem: files))
    }
}
