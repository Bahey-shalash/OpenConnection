import PolicyCore
@testable import OpenConnectionKit
import Foundation
import Testing

/// Whole-configuration replacements (`restoreBackup`, `replace`, `importBackup`) are refused while rule editing is locked and
/// while the service sent only part of its blocklists.
extension RuleRepositoryTests {
    /// The three whole-configuration replacements, each one a case so that each is judged alone.
    enum Replacement: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case restoreBackup, replace, importBackup
        var testDescription: String { rawValue }
    }

    private func backupFile() throws -> (Data, LSBackupImportResult) {
        let origin = makeStore()
        try origin.add(domainRule(.deny, "incoming.example.com", id: "incoming"))
        let controller = BackupController(
            store: origin, authorizer: FixedAuthorizer(true), vault: DirectoryBackupVault(directory: URL(fileURLWithPath: "/nonexistent")))
        let data = try controller.exportBackup(lossless: true).data
        return (data, try LSBackup.import(data, options: LSBackupImportOptions(now: FixedAppState.created)))
    }

    private func attempt(_ replacement: Replacement, on store: RuleStore) throws {
        switch replacement {
        case .restoreBackup: try store.restoreBackup(try backupFile().1)
        case .replace: try store.replace(with: Policy(rules: []))
        case .importBackup: try store.repository.importBackup(try makeStoreWithRule().exportBackup())
        }
    }

    private func makeStoreWithRule() throws -> RuleStore {
        let store = makeStore()
        try store.add(domainRule(.allow, "other.example.com", id: "other"))
        return store
    }

    /// Pins invariants.md M28 (and M29, F30): with rule editing locked each replacement throws `locked` and nothing changes.
    @Test("a locked store refuses every whole-configuration replacement", arguments: [Replacement.restoreBackup, .replace, .importBackup])
    func lockedStoreRefusesEveryWholeConfigurationReplacement(replacement: Replacement) throws {
        let store = try makeStoreWithRule()
        store.settings.security.allowRuleEditing = false
        #expect(throws: StoreError.locked) { try attempt(replacement, on: store) }
        #expect(store.rules.map(\.id) == ["other"])
    }

    /// Pins invariants.md M28 and M29: when the service sent only part of its blocklists each replacement is refused and nothing changes.
    @Test("partial blocklists refuse every whole-configuration replacement", arguments: [Replacement.restoreBackup, .replace, .importBackup])
    func partialBlocklistsRefuseEveryWholeConfigurationReplacement(replacement: Replacement) async throws {
        let backend = FakeBackend()
        await backend.setPush(false)
        let store = makeStore()
        await store.attach(backend)
        try store.add(domainRule(.allow, "other.example.com", id: "other"))
        store.partialBlocklists = ["some-list": 40]
        let error = #expect(throws: StoreError.self) { try attempt(replacement, on: store) }
        guard case .invalid(let message)? = error else {
            Issue.record("\(replacement): \(String(describing: error))")
            return
        }
        #expect(message.contains("only part of its blocklists"), "\(replacement)")
        #expect(store.rules.map(\.id) == ["other"])
        store.partialBlocklists = [:]
        #expect(throws: Never.self, "a complete list lets the replacement through") { try store.replace(with: Policy(rules: [])) }
    }

    /// Pins invariants.md M28: a complete configuration lets each replacement through (local mode ignores partial lists).
    @Test("an unlocked local store accepts each replacement", arguments: [Replacement.restoreBackup, .replace, .importBackup])
    func unlockedLocalStoreAcceptsEachReplacement(replacement: Replacement) throws {
        let store = try makeStoreWithRule()
        store.partialBlocklists = ["some-list": 40]
        #expect(throws: Never.self, "\(replacement)") { try attempt(replacement, on: store) }
    }
}
