import FileSystemPort
import Foundation
import PolicyCore
import SharedTestSupport
import Testing

@testable import DaemonHost

/// Pins the end state of the daemon's storage on the live file system (invariants.md D02): the boundary reads a symbolic link itself,
/// not what it points to, and after a full host run every file the daemon wrote is owner-only (0600) and owned by the daemon's user,
/// and every folder is 0700. The permission rules are pinned without a disk by `LocalStorageBoundaryTests`.
@Suite(.tags(.integration))
struct LocalStorageBoundaryIntegrationTests {
    private let scratch = ScratchFolder("daemon-storage")

    /// End to end on the live file system: the boundary reads a symbolic link itself, not what it points to.
    @Test("a symbolic link is refused as storage")
    func symbolicLinkIsRefusedAsStorage() throws {
        let folder = try scratch.privateDirectory()
        let real = folder.appendingPathComponent("real")
        try Data("x".utf8).write(to: real)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: real.path)
        let link = folder.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let boundary = LocalStorageBoundary(fileSystem: LiveFileSystem())
        #expect(throws: Never.self) { try boundary.validateFile(real, required: true) }
        #expect(throws: (any Error).self) { try boundary.validateFile(link, required: true) }
    }

    /// Pins invariants.md D02: a host run leaves no file or folder wider than owner-only, and nothing owned by another user.
    @Test("every file and folder after a host run is private")
    func everyFileAndFolderAfterAHostRunIsPrivate() async throws {
        let folder = try scratch.privateDirectory()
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

        // The enumerator lists resolved paths, and the temporary folder sits behind the /var symbolic link.
        let root = try #require(realPath(folder))
        let entries = try everything(in: folder)
        var checked: [String] = []
        for url in entries {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            let mode = (attributes[.posixPermissions] as? NSNumber)?.uint16Value ?? 0xffff
            let owner = (attributes[.ownerAccountID] as? NSNumber)?.uint32Value ?? UInt32.max
            let isDirectory = (attributes[.type] as? FileAttributeType) == .typeDirectory
            let relative = String(url.path.dropFirst(root.count))
            checked.append(relative)
            #expect(owner == geteuid(), "owner of \(relative)")
            #expect(mode == (isDirectory ? 0o700 : 0o600), "mode of \(relative)")
        }
        #expect(checked.contains("/configuration.enc"))
        // The history lives in the statistics store; the retired archive is not written any more (behaviour change 7).
        #expect(checked.contains("/history.enc.traffic/traffic.snapshot"))
        #expect(!checked.contains("/history.enc"))
    }

    /// The path with every symbolic link resolved, as the enumerator spells it (`/private/var/...`).
    private func realPath(_ url: URL) -> String? {
        guard let resolved = realpath(url.path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private func everything(in folder: URL) throws -> [URL] {
        let enumerator = try #require(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil))
        return enumerator.compactMap { $0 as? URL }
    }
}
