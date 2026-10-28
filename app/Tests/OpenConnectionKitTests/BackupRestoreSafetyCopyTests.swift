import XCTest
import PolicyCore
@testable import OpenConnectionKit

/// The restore keeps a copy of the current configuration first, and a copy that cannot be made stops the restore.
@MainActor final class BackupRestoreSafetyCopyTests: XCTestCase {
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
    func testTheCopyIsMadeBeforeTheConfigurationIsReplaced() async throws {
        let store = makeStore()
        try store.add(domainRule(.allow, "old.example.com", id: "old"))
        let vault = ProbeVault(rulesNow: { store.rules.map(\.id) })
        let wizard = BackupController(store: store, authorizer: FixedAuthorizer(true), vault: vault)
        wizard.choose(data: try file(), name: "x.lsbackup")
        await wizard.performImport()
        XCTAssertEqual(vault.rulesWhenCopied, ["old"])
        XCTAssertEqual(store.rules.map(\.id), ["incoming"])
        XCTAssertEqual(wizard.outcome?.success, true)
        XCTAssertEqual(wizard.outcome?.copyPath, "/vault/copy.lsbackup")
    }

    /// Pins invariants.md M25: when the copy fails nothing is restored and the user is told.
    func testAFailedCopyStopsTheRestore() async throws {
        let store = makeStore()
        try store.add(domainRule(.allow, "old.example.com", id: "old"))
        let vault = ProbeVault(rulesNow: { [] })
        vault.failing = true
        let wizard = BackupController(store: store, authorizer: FixedAuthorizer(true), vault: vault)
        wizard.choose(data: try file(), name: "x.lsbackup")
        await wizard.performImport()
        XCTAssertEqual(store.rules.map(\.id), ["old"], "nothing was replaced")
        XCTAssertNil(wizard.outcome)
        XCTAssertEqual(wizard.page, .review)
        XCTAssertTrue(wizard.error?.contains("nothing was restored") == true, wizard.error ?? "no error")
    }

    /// Pins invariants.md M25: the file is read and checked before anything changes, and the review lists findings from it.
    func testChoosingTheFileChangesNothingUntilConfirmed() throws {
        let store = makeStore()
        try store.add(domainRule(.allow, "old.example.com", id: "old"))
        let wizard = BackupController(store: store, authorizer: FixedAuthorizer(true), vault: ProbeVault(rulesNow: { [] }))
        wizard.choose(data: try file(), name: "x.lsbackup")
        XCTAssertEqual(wizard.page, .review)
        XCTAssertNotNil(wizard.preview)
        XCTAssertEqual(store.rules.map(\.id), ["old"])
        wizard.choose(data: Data("not json".utf8), name: "bad.lsbackup")
        XCTAssertNotNil(wizard.error)
        XCTAssertEqual(store.rules.map(\.id), ["old"])
    }
}
