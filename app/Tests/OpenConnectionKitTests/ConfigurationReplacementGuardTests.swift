import XCTest
import PolicyCore
@testable import OpenConnectionKit

/// Whole-configuration replacements (`restoreBackup`, `replace`, `importBackup`) are refused while rule editing is locked and
/// while the service sent only part of its blocklists.
@MainActor final class ConfigurationReplacementGuardTests: XCTestCase {
    private func backupFile() throws -> (Data, LSBackupImportResult) {
        let origin = makeStore()
        try origin.add(domainRule(.deny, "incoming.example.com", id: "incoming"))
        let controller = BackupController(
            store: origin, authorizer: FixedAuthorizer(true), vault: DirectoryBackupVault(directory: URL(fileURLWithPath: "/nonexistent")))
        let data = try controller.exportBackup(lossless: true).data
        return (data, try LSBackup.import(data, options: LSBackupImportOptions(now: FixedAppState.created)))
    }
    private func attempts(_ store: RuleStore) throws -> [(String, () throws -> Void)] {
        let (_, result) = try backupFile()
        let appState = try makeStoreWithRule().exportBackup()
        return [
            ("restoreBackup", { try store.restoreBackup(result) }), ("replace", { try store.replace(with: Policy(rules: [])) }),
            ("importBackup", { try store.repository.importBackup(appState) })
        ]
    }
    private func makeStoreWithRule() throws -> RuleStore {
        let store = makeStore()
        try store.add(domainRule(.allow, "other.example.com", id: "other"))
        return store
    }

    /// Pins invariants.md M28 (and M29, F30): with rule editing locked each replacement throws `locked` and nothing changes.
    func testALockedStoreRefusesEveryWholeConfigurationReplacement() throws {
        let store = try makeStoreWithRule()
        store.settings.security.allowRuleEditing = false
        for (name, attempt) in try attempts(store) {
            XCTAssertThrowsError(try attempt(), name) { XCTAssertEqual($0 as? StoreError, .locked, name) }
        }
        XCTAssertEqual(store.rules.map(\.id), ["other"])
    }

    /// Pins invariants.md M28 and M29: when the service sent only part of its blocklists each replacement is refused and nothing changes.
    func testPartialBlocklistsRefuseEveryWholeConfigurationReplacement() async throws {
        let backend = FakeBackend()
        await backend.setPush(false)
        let store = makeStore()
        await store.attach(backend)
        try store.add(domainRule(.allow, "other.example.com", id: "other"))
        store.partialBlocklists = ["some-list": 40]
        for (name, attempt) in try attempts(store) {
            XCTAssertThrowsError(try attempt(), name) {
                guard case StoreError.invalid(let message) = $0 else { return XCTFail("\(name): \($0)") }
                XCTAssertTrue(message.contains("only part of its blocklists"), name)
            }
        }
        XCTAssertEqual(store.rules.map(\.id), ["other"])
        store.partialBlocklists = [:]
        XCTAssertNoThrow(try store.replace(with: Policy(rules: [])), "a complete list lets the replacement through")
    }

    /// Pins invariants.md M28: a complete configuration lets each replacement through (local mode ignores partial lists).
    func testAnUnlockedLocalStoreAcceptsEachReplacement() throws {
        let store = try makeStoreWithRule()
        store.partialBlocklists = ["some-list": 40]
        for (name, attempt) in try attempts(store) { XCTAssertNoThrow(try attempt(), name) }
    }
}
