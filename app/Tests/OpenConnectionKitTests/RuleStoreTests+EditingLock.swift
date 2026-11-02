import Foundation
import PolicyCore
import Testing
@testable import OpenConnectionKit

/// `security.allowRuleEditing` is enforced in `RuleStore`; `allowProfileSwitching` is a separate switch.
extension RuleStoreTests {
    /// One change the lock refuses, as the Rules page or an import would make it.
    enum LockedChange: String, Sendable, CustomTestStringConvertible {
        case addGroup, setGroupEnabled, renameGroup, deleteGroup, importBlocklist, importRules, update, makePermanent, deleteProfile, replace
        var testDescription: String { rawValue }

        @MainActor func attempt(on store: RuleStore, group: String, list: String) throws {
            let repository = store.repository
            switch self {
            case .addGroup: _ = try store.addGroup(name: "New")
            case .setGroupEnabled: try repository.setGroupEnabled(false, groupID: group)
            case .renameGroup: try repository.renameGroup(group, name: "Other", details: "")
            case .deleteGroup: try repository.deleteGroup(group, deleteRules: true)
            case .importBlocklist: _ = try store.importBlocklist(Data("ads.example.com\n".utf8), name: "x", into: list)
            case .importRules: try repository.importRules([domainRule()], intoGroup: group, strategy: .retainExisting)
            case .update: try store.update(domainRule(.deny, "example.com", id: "a"))
            case .makePermanent: try repository.makePermanent(ruleIDs: ["a"])
            case .deleteProfile: try repository.deleteProfile("p1", deleteRules: true)
            case .replace: try store.replace(with: Policy(rules: []))
            }
        }
    }

    private func lockedStore() throws -> RuleStore {
        let store = makeStore()
        try store.add(domainRule(.allow, "example.com", id: "a"))
        _ = try store.addGroup(name: "Mine")
        _ = try store.addGroup(name: "List", isBlocklist: true)
        try store.addProfile(Profile(id: "p1", name: "Work"))
        store.settings.security.allowRuleEditing = false
        return store
    }

    /// Pins invariants.md F30: with the lock on, groups, blocklists and profile deletion cannot be created, changed or deleted.
    @Test(
        "a change of groups, blocklists or profiles is refused while rule editing is locked and changes nothing",
        arguments: [
            LockedChange.addGroup, .setGroupEnabled, .renameGroup, .deleteGroup, .importBlocklist, .importRules, .update, .makePermanent, .deleteProfile,
            .replace
        ])
    func changeIsRefusedWhileRuleEditingIsLockedAndChangesNothing(change: LockedChange) throws {
        let store = try lockedStore()
        let group = try #require(store.repository.ruleGroups.first)
        let list = try #require(store.blocklists.first)
        #expect(throws: StoreError.locked) { try change.attempt(on: store, group: group.id, list: list.id) }
        #expect(store.rules.map(\.id) == ["a"])
        #expect(store.repository.groups.count == 2)
        #expect(store.profiles.map(\.id) == ["p1"])
    }

    /// Pins invariants.md F30: reading is unaffected, and the lock comes from the setting (also one loaded with the store).
    @Test("reading is unaffected by the lock and the lock follows the setting")
    func readingIsUnaffectedByTheLockAndTheLockFollowsTheSetting() throws {
        let store = try lockedStore()
        #expect(store.editingLocked)
        #expect(store.rules.count == 1)
        #expect(store.rule("a") != nil)
        #expect(throws: Never.self) { try store.repository.exportRules(inGroup: "none") }
        let dir = try scratch.directory()
        let persistence = JSONFilePersistence(url: dir.appendingPathComponent("configuration.json"))
        let first = makeStore(persistence: persistence)
        first.settings.security.allowRuleEditing = false
        #expect(makeStore(persistence: persistence).editingLocked, "a store loaded from a locked state starts locked")
        #expect(AppSettings().security.allowRuleEditing, "the lock is off by default")
        #expect(AppSettings().security.allowProfileSwitching)
    }
}
