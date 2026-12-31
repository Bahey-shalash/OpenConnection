import PolicyCore
@testable import OpenConnectionKit
import Foundation
import PortsTestSupport
import Testing

/// The restore keeps a copy of the current configuration first, and a copy that cannot be made stops the restore.
extension BackupControllerTests {
    private struct VaultError: Error {}

    private final class ProbeVault: BackupVaulting, @unchecked Sendable {
        var failing = false
        var rulesWhenCopied: [String]?
        let rulesNow: @MainActor @Sendable () -> [String]
        init(rulesNow: @escaping @MainActor @Sendable () -> [String]) { self.rulesNow = rulesNow }
        func saveCopy(lsbackup: Data, appState: Data, now: Date) throws -> URL {
            if failing { throw VaultError() }
            rulesWhenCopied = MainActor.assumeIsolated { rulesNow() }
            return URL(fileURLWithPath: "/vault/copy.lsbackup")
        }
        func copies() -> [URL] { [] }
    }

    private func file() throws -> Data {
        let origin = makeStore()
        try origin.add(domainRule(.deny, "incoming.example.com", id: "incoming"))
        return try BackupController(store: origin, authorizer: FixedAuthorizer(true), vault: ProbeVault(rulesNow: { [] })).exportBackup(lossless: true).data
    }

    /// Pins invariants.md M25: the copy of the current configuration is made before the configuration is replaced.
    @Test("the copy is made before the configuration is replaced")
    func copyIsMadeBeforeTheConfigurationIsReplaced() async throws {
        let store = makeStore()
        try store.add(domainRule(.allow, "old.example.com", id: "old"))
        let vault = ProbeVault(rulesNow: { store.rules.map(\.id) })
        let wizard = BackupController(store: store, authorizer: FixedAuthorizer(true), vault: vault)
        wizard.choose(data: try file(), name: "x.lsbackup")
        await wizard.performImport()
        #expect(vault.rulesWhenCopied == ["old"])
        #expect(store.rules.map(\.id) == ["incoming"])
        #expect(wizard.outcome?.success == true)
        #expect(wizard.outcome?.copyPath == "/vault/copy.lsbackup")
    }

    /// Pins invariants.md M25: when the copy fails nothing is restored and the user is told.
    @Test("a failed copy stops the restore")
    func failedCopyStopsTheRestore() async throws {
        let store = makeStore()
        try store.add(domainRule(.allow, "old.example.com", id: "old"))
        let vault = ProbeVault(rulesNow: { [] })
        vault.failing = true
        let wizard = BackupController(store: store, authorizer: FixedAuthorizer(true), vault: vault)
        wizard.choose(data: try file(), name: "x.lsbackup")
        await wizard.performImport()
        #expect(store.rules.map(\.id) == ["old"], "nothing was replaced")
        #expect(wizard.outcome == nil)
        #expect(wizard.page == .review)
        #expect(wizard.error?.contains("nothing was restored") == true, "\(wizard.error ?? "no error")")
    }

    /// Pins invariants.md M25: the file is read and checked before anything changes, and the review lists findings from it.
    @Test("choosing the file changes nothing until it is confirmed")
    func choosingTheFileChangesNothingUntilConfirmed() throws {
        let store = makeStore()
        try store.add(domainRule(.allow, "old.example.com", id: "old"))
        let wizard = BackupController(store: store, authorizer: FixedAuthorizer(true), vault: ProbeVault(rulesNow: { [] }))
        wizard.choose(data: try file(), name: "x.lsbackup")
        #expect(wizard.page == .review)
        #expect(wizard.preview != nil)
        #expect(store.rules.map(\.id) == ["old"])
        wizard.choose(data: Data("not json".utf8), name: "bad.lsbackup")
        #expect(wizard.error != nil)
        #expect(store.rules.map(\.id) == ["old"])
    }

    /// The names carry the local time, so after a flight west or a clock set back the new copy looked like the oldest and went at once.
    @Test("the copy just made and the one before it stay when the clock went back")
    func copyJustMadeStaysWhenTheClockWentBack() throws {
        let fs = InMemoryFileSystem()
        let vault = DirectoryBackupVault(directory: URL(fileURLWithPath: "/state/Backups"), keep: 2, fileSystem: fs)
        var made: TimeInterval = 1_800_000_000
        func save(at seconds: TimeInterval) throws -> URL {
            // The disk's time of writing goes on although the local time went back.
            made += 10
            fs.now = { [made] in Date(timeIntervalSince1970: made) }
            return try vault.saveCopy(lsbackup: Data("{}".utf8), appState: Data("{}".utf8), now: Date(timeIntervalSince1970: seconds))
        }
        _ = try save(at: 1_800_000_000)
        _ = try save(at: 1_800_000_010)
        let third = try save(at: 1_799_990_000)
        #expect(fs.exists(third), "the path that the page names is there")
        let fourth = try save(at: 1_799_990_010)
        #expect(vault.copies().map(\.lastPathComponent) == [fourth, third].map(\.lastPathComponent), "the newest two, in the order they were made")
    }
}
