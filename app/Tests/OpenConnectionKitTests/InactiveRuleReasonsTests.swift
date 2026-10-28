import PolicyCore
import XCTest

@testable import OpenConnectionKit

/// BUG-CFG-03: every way `RuleStore.isActive` says no has a reason in the editor's "Inactive" notice.
@MainActor final class InactiveRuleReasonsTests: XCTestCase {
    func testAGroupSwitchedOffInTheActiveProfileIsNamedAsTheReason() throws {
        let store = makeStore()
        let group = try store.addGroup(name: "Work apps")
        var rule = domainRule()
        rule.groupID = group.id
        try store.add(rule)
        var candidate = store.policy
        candidate.groups?[0].disabledInProfiles = ["work"]
        try store.commit(candidate)
        store.activeProfileID = "work"
        let stored = try XCTUnwrap(store.rule(rule.id))
        XCTAssertFalse(store.isActive(stored))
        XCTAssertEqual(InactiveRuleReasons.reasons(for: stored, in: store), [tr("its group is switched off in the active profile")])
        XCTAssertFalse(InactiveRuleReasons.sentence(for: stored, in: store).contains("because ."), "the sentence has a reason")
    }
    func testEveryInactiveRuleHasAtLeastOneReason() throws {
        let store = makeStore()
        var disabled = domainRule()
        disabled.enabled = false
        try store.add(disabled)
        let group = try store.addGroup(name: "Off")
        var grouped = domainRule()
        grouped.groupID = group.id
        try store.add(grouped)
        try store.setGroupEnabled(false, groupID: group.id)
        for id in [disabled.id, grouped.id] {
            let rule = try XCTUnwrap(store.rule(id))
            XCTAssertFalse(store.isActive(rule))
            XCTAssertFalse(InactiveRuleReasons.reasons(for: rule, in: store).isEmpty, "no reason for \(id)")
        }
    }
    func testAnActiveRuleHasNoReasonAndTheSentenceNeverEndsEmpty() throws {
        let store = makeStore()
        let rule = try store.add(domainRule())
        XCTAssertTrue(InactiveRuleReasons.reasons(for: rule, in: store).isEmpty)
        XCTAssertEqual(InactiveRuleReasons.sentence(for: rule, in: store), tr("Inactive."))
    }
}
