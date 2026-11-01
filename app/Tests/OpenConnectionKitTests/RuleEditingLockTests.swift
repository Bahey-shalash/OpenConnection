import XCTest
import PolicyCore
@testable import OpenConnectionKit

/// `security.allowRuleEditing` is enforced in `RuleStore`; `allowProfileSwitching` is a separate switch.
@MainActor final class RuleEditingLockTests: XCTestCase {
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
    func testGroupsBlocklistsAndProfileDeletionAreRefusedWhileLocked() throws {
        let store = try lockedStore()
        let group = try XCTUnwrap(store.repository.ruleGroups.first)
        let list = try XCTUnwrap(store.blocklists.first)
        let refusals: [(String, () throws -> Void)] = [
            ("addGroup", { _ = try store.addGroup(name: "New") }), ("setGroupEnabled", { try store.repository.setGroupEnabled(false, groupID: group.id) }),
            ("renameGroup", { try store.repository.renameGroup(group.id, name: "Other", details: "") }),
            ("deleteGroup", { try store.repository.deleteGroup(group.id, deleteRules: true) }),
            ("importBlocklist", { _ = try store.importBlocklist(Data("ads.example.com\n".utf8), name: "x", into: list.id) }),
            ("importRules", { try store.repository.importRules([domainRule()], intoGroup: group.id, strategy: .retainExisting) }),
            ("update", { try store.update(domainRule(.deny, "example.com", id: "a")) }),
            ("makePermanent", { try store.repository.makePermanent(ruleIDs: ["a"]) }),
            ("deleteProfile", { try store.repository.deleteProfile("p1", deleteRules: true) }), ("replace", { try store.replace(with: Policy(rules: [])) })
        ]
        for (name, attempt) in refusals {
            XCTAssertThrowsError(try attempt(), name) { XCTAssertEqual($0 as? StoreError, .locked, name) }
        }
        XCTAssertEqual(store.rules.map(\.id), ["a"])
        XCTAssertEqual(store.repository.groups.count, 2)
        XCTAssertEqual(store.profiles.map(\.id), ["p1"])
    }

    /// Pins invariants.md F30: reading is unaffected, and the lock comes from the setting (also one loaded with the store).
    func testReadingIsUnaffectedAndTheLockFollowsTheSetting() throws {
        let store = try lockedStore()
        XCTAssertTrue(store.editingLocked)
        XCTAssertEqual(store.rules.count, 1)
        XCTAssertNotNil(store.rule("a"))
        XCTAssertNoThrow(try store.repository.exportRules(inGroup: "none"))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("oc-lock-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let persistence = JSONFilePersistence(url: dir.appendingPathComponent("configuration.json"))
        let first = makeStore(persistence: persistence)
        first.settings.security.allowRuleEditing = false
        XCTAssertTrue(makeStore(persistence: persistence).editingLocked, "a store loaded from a locked state starts locked")
        XCTAssertTrue(AppSettings().security.allowRuleEditing, "the lock is off by default")
        XCTAssertTrue(AppSettings().security.allowProfileSwitching)
    }

    /// Pins invariants.md F30: the profile controller checks `allowProfileSwitching`, not the rule lock.
    func testProfileSwitchingHasItsOwnSwitch() throws {
        let store = try lockedStore()
        let controller = ProfileController(store: store)
        XCTAssertNoThrow(try controller.activate("p1"), "the rule lock does not stop a profile change")
        XCTAssertEqual(store.activeProfileID, "p1")
        store.settings.security.allowProfileSwitching = false
        XCTAssertThrowsError(try controller.activate(nil))
        XCTAssertEqual(store.activeProfileID, "p1")
    }

    /// Pins invariants.md F30 (BUG-MDL-15): adding or changing a profile is a rule edit, so it is refused while the lock is on,
    /// whatever the profile switching switch says.
    func testProfileEditsAreRefusedWhileLocked() throws {
        let store = try lockedStore()
        XCTAssertTrue(store.settings.security.allowProfileSwitching)
        XCTAssertThrowsError(try store.addProfile(Profile(id: "p2", name: "Home"))) { XCTAssertEqual($0 as? StoreError, .locked) }
        XCTAssertThrowsError(try store.updateProfile(Profile(id: "p1", name: "Work", mode: .silentAllow))) { XCTAssertEqual($0 as? StoreError, .locked) }
        let controller = ProfileController(store: store)
        XCTAssertThrowsError(try controller.setMode(.silentAllow, for: "p1")) { XCTAssertEqual($0 as? StoreError, .locked) }
        XCTAssertThrowsError(try controller.rename("p1", to: "Office")) { XCTAssertEqual($0 as? StoreError, .locked) }
        XCTAssertEqual(store.profiles.map(\.id), ["p1"])
        XCTAssertEqual(store.profiles.first?.name, "Work")
        XCTAssertNotEqual(store.profiles.first?.mode, .silentAllow)
        store.settings.security.allowRuleEditing = true
        XCTAssertNoThrow(try store.addProfile(Profile(id: "p2", name: "Home")))
        XCTAssertNoThrow(try store.updateProfile(Profile(id: "p2", name: "Home 2")))
    }

    /// Pins invariants.md F30: an alert answered while locked still sends its verdict and reports that the rule was not saved.
    func testAnAlertAnsweredWhileLockedStillSendsTheVerdict() async throws {
        let store = makeStore()
        store.settings.security.allowRuleEditing = false
        let source = FakeSource([sampleRequest()])
        let alerts = AlertCoordinator()
        alerts.context.source = source
        alerts.context.authoring = store.repository
        alerts.context.settings = { store.settings.alert }
        await alerts.refresh()
        alerts.queue.choice.lifetime = .forever
        await alerts.submit(.allow)
        let answers = await source.answers.map(\.1)
        XCTAssertEqual(answers, [.allow])
        XCTAssertTrue(store.rules.isEmpty)
        XCTAssertTrue(alerts.status.lowercased().contains("not saved") || alerts.status.lowercased().contains("editing"), alerts.status)
    }
}
