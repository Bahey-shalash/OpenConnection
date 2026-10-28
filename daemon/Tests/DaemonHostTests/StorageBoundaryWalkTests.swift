import CryptoKit
import Foundation
import XCTest
@testable import DaemonHost
import PolicyCore

/// Pins the end state of the daemon's storage (invariants.md D02): after a full host run every file the daemon wrote is owner-only
/// (0600) and owned by the daemon's user, and every folder is 0700. The symlink and writable-ancestor refusals are pinned by
/// `DaemonHostTests.testSymlinkAndWritableStorageRejected`.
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
        let runtime = try await DaemonRuntime.prepare(settings: settings, keys: keys)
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
        XCTAssertTrue(checked.contains("/history.enc"))
    }

    private func everything(in folder: URL) throws -> [URL] {
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil))
        return enumerator.compactMap { $0 as? URL }
    }
}
