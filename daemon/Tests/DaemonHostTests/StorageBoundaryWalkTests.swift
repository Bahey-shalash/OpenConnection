import CryptoKit
import FileSystemPort
import Foundation
import PortsTestSupport
import XCTest
@testable import DaemonHost
import PolicyCore

/// Pins the end state of the daemon's storage (invariants.md D02): after a full host run every file the daemon wrote is owner-only
/// (0600) and owned by the daemon's user, and every folder is 0700. The refusals of the boundary are pinned by `LocalStorageBoundaryTests`
/// and, for a symbolic link on a real disk, `DaemonHostTests.testSymlinkStorageRejected`.
final class StorageBoundaryWalkTests: XCTestCase {
    /// Pins invariants.md D02: a host run leaves no file or folder wider than owner-only, and nothing owned by another user.
    func testEveryFileAndFolderAfterAHostRunIsPrivate() async throws {
        let folder = URL(fileURLWithPath: "/private/tmp/daemon-storage-walk-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        TestDirectoryCleanup.track(folder)
        let settings = DaemonSettings(
            providerTeam: "A1B2C3D4E5", providerBundleIdentifier: "local.openconnection.filter", agentTeam: "A1B2C3D4E5",
            agentBundleIdentifier: "local.openconnection.app", providerMachService: "local.openconnection.policy.provider",
            agentMachService: "local.openconnection.policy.agent", configurationPath: folder.appendingPathComponent("configuration.enc").path,
            historyPath: folder.appendingPathComponent("history.enc").path, keychainAccount: "master-v1", keyIdentifier: "configuration-v1")
        let keys = try KeychainKeyProvider(account: settings.keychainAccount, keyIdentifier: settings.keyIdentifier, backend: FixedKeychain())
        _ = try await EncryptedConfigurationStore(url: URL(fileURLWithPath: settings.configurationPath), keys: keys)
            .save(Configuration(policy: Policy(rules: [])), keyIdentifier: settings.keyIdentifier, expectedRevision: nil)
        let runtime = try await DaemonRuntime.prepare(settings: settings, keys: keys, environment: .testing())
        try await runtime.flushHistory()
        try await runtime.stop()

        let entries = try everything(in: folder)
        var checked: [String] = []
        for url in entries {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            let mode = (attributes[.posixPermissions] as? NSNumber)?.uint16Value ?? 0xffff
            let owner = (attributes[.ownerAccountID] as? NSNumber)?.uint32Value ?? UInt32.max
            let isDirectory = (attributes[.type] as? FileAttributeType) == .typeDirectory
            let relative = String(url.path.dropFirst(folder.path.count))
            checked.append(relative)
            XCTAssertEqual(owner, geteuid(), "owner of \(relative)")
            XCTAssertEqual(mode, isDirectory ? 0o700 : 0o600, "mode of \(relative)")
        }
        XCTAssertTrue(checked.contains("/configuration.enc"))
        // The history lives in the statistics store; the retired archive is not written any more (behaviour change 7).
        XCTAssertTrue(checked.contains("/history.enc.traffic/traffic.snapshot"))
        XCTAssertFalse(checked.contains("/history.enc"))
    }

    private func everything(in folder: URL) throws -> [URL] {
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil))
        return enumerator.compactMap { $0 as? URL }
    }
}

/// The storage boundary's rule (invariants.md D02) without a disk: every attribute it reads, one row each, and what the file and the
/// directory checks do with a missing, required or untrusted path.
final class LocalStorageBoundaryTests: XCTestCase {
    private let me: UInt32 = 501

    private func attributes(_ kind: FileKind = .regular, mode: UInt16 = 0o600, owner: UInt32 = 501) -> FileAttributes {
        FileAttributes(kind: kind, size: 0, mode: mode, ownerID: owner, groupID: 20, modified: Date(timeIntervalSince1970: 0))
    }

    /// Pins invariants.md D02: regular (or a directory where one is expected), owned by root or this user, writable by nobody else.
    func testPermitsTable() {
        let rows: [(String, FileAttributes, Bool, Bool)] = [
            ("own file 0600", attributes(), false, true),
            ("own file 0644", attributes(mode: 0o644), false, true),
            ("own file 0400", attributes(mode: 0o400), false, true),
            ("root's file", attributes(owner: 0), false, true),
            ("another user's file", attributes(owner: 502), false, false),
            ("group writable", attributes(mode: 0o620), false, false),
            ("world writable", attributes(mode: 0o602), false, false),
            ("0666", attributes(mode: 0o666), false, false),
            ("symbolic link", attributes(.symbolicLink, mode: 0o755), false, false),
            ("directory where a file is expected", attributes(.directory, mode: 0o700), false, false),
            ("other kind", attributes(.other), false, false),
            ("own directory 0700", attributes(.directory, mode: 0o700), true, true),
            ("root's directory 0755", attributes(.directory, mode: 0o755, owner: 0), true, true),
            ("world-writable directory 0777", attributes(.directory, mode: 0o777), true, false),
            ("group-writable directory", attributes(.directory, mode: 0o770), true, false),
            ("another user's directory", attributes(.directory, mode: 0o700, owner: 502), true, false),
            ("file where a directory is expected", attributes(), true, false),
            ("link where a directory is expected", attributes(.symbolicLink, mode: 0o755), true, false)
        ]
        for (name, attributes, directory, expected) in rows {
            XCTAssertEqual(LocalStorageBoundary.permits(attributes, directory: directory, effectiveUserID: me), expected, name)
        }
    }

    func testFileAndDirectoryChecksReadTheParentAndThePath() throws {
        let disk = InMemoryFileSystem(ownerID: me)
        let folder = URL(fileURLWithPath: "/var/oc")
        try disk.createDirectory(folder, mode: 0o700)
        let boundary = LocalStorageBoundary(fileSystem: disk, effectiveUserID: me)
        let file = folder.appendingPathComponent("configuration.enc")
        XCTAssertNoThrow(try boundary.validateFile(file, required: false), "a missing optional file is fine")
        XCTAssertThrowsError(try boundary.validateFile(file, required: true)) { XCTAssertEqual($0 as? DaemonHostError, .configurationMissing) }
        disk.seed(file, Data("x".utf8), mode: 0o600)
        XCTAssertNoThrow(try boundary.validateFile(file, required: true))
        disk.seed(file, Data("x".utf8), mode: 0o666)
        XCTAssertThrowsError(try boundary.validateFile(file, required: true)) {
            guard case .unsafePath? = $0 as? DaemonHostError else { return XCTFail("\($0)") }
        }
        XCTAssertNoThrow(try boundary.validateDirectory(folder.appendingPathComponent("not-created-yet")))
        try disk.setMode(folder, mode: 0o777)
        XCTAssertThrowsError(try boundary.validateFile(file, required: false), "an untrusted parent refuses even a missing file")
        XCTAssertThrowsError(try boundary.validateDirectory(folder.appendingPathComponent("traffic")), "a world-writable parent is not acceptable")
        XCTAssertThrowsError(try boundary.validateDirectory(folder), "a world-writable directory is not acceptable storage")
        XCTAssertThrowsError(try boundary.validateFile(URL(string: "https://example.com/x")!, required: false), "only local files")
    }

    /// A read the boundary cannot make is no pass: the error goes to the caller.
    func testAnUnreadableParentFailsTheCheck() throws {
        let disk = InMemoryFileSystem(ownerID: me)
        let folder = URL(fileURLWithPath: "/var/oc")
        try disk.createDirectory(folder, mode: 0o700)
        disk.failNext(.attributes, at: folder, with: .permissionDenied(folder.path))
        XCTAssertThrowsError(try LocalStorageBoundary(fileSystem: disk, effectiveUserID: me).validateFile(folder.appendingPathComponent("x"), required: false))
    }
}
