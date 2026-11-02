import PolicyCore
import PortsTestSupport
import Testing
@testable import OpenConnectionKit

/// BUG-CFG-03: every way `RuleStore.isActive` says no has a reason in the editor's "Inactive" notice.
@MainActor struct InactiveRuleReasonsTests {
    @Test("a group switched off in the active profile is named as the reason")
    func groupSwitchedOffInTheActiveProfileIsNamedAsTheReason() throws {
        let store = makeStore()
        let group = try store.addGroup(name: "Work apps")
        var rule = domainRule()
        rule.groupID = group.id
        try store.add(rule)
        var candidate = store.repository.policy
        candidate.groups?[0].disabledInProfiles = ["work"]
        try store.repository.commit(candidate)
        store.activeProfileID = "work"
        let stored = try #require(store.rule(rule.id))
        #expect(!store.isActive(stored))
        #expect(InactiveRuleReasons.reasons(for: stored, in: store.repository) == [tr("its group is switched off in the active profile")])
        #expect(!InactiveRuleReasons.sentence(for: stored, in: store.repository).contains("because ."), "the sentence has a reason")
    }

    @Test("every inactive rule has at least one reason")
    func everyInactiveRuleHasAtLeastOneReason() throws {
        let store = makeStore()
        var disabled = domainRule()
        disabled.enabled = false
        try store.add(disabled)
        let group = try store.addGroup(name: "Off")
        var grouped = domainRule()
        grouped.groupID = group.id
        try store.add(grouped)
        try store.repository.setGroupEnabled(false, groupID: group.id)
        for id in [disabled.id, grouped.id] {
            let rule = try #require(store.rule(id))
            #expect(!store.isActive(rule))
            #expect(!InactiveRuleReasons.reasons(for: rule, in: store.repository).isEmpty, "no reason for \(id)")
        }
    }

    /// The reasons come from `RuleActivity`, so the filter switch and a passed date are named, in the order the engine's checks run.
    @Test("the filter switch and a passed date are named in order")
    func filterSwitchAndAPassedDateAreNamedInOrder() throws {
        let clock = ManualClock()
        let store = makeStore(clock)
        var rule = domainRule()
        rule.lifetime = Lifetime(.untilDate, deadline: clock.now().addingTimeInterval(10))
        try store.add(rule)
        let stored = try #require(store.rule(rule.id))
        #expect(store.isActive(stored))
        clock.advance(by: 10)
        #expect(store.isActive(stored), "a rule is still live at its deadline")
        clock.advance(by: 1)
        #expect(InactiveRuleReasons.reasons(for: stored, in: store.repository) == [tr("it has expired")])
        store.settings.general.filterEnabled = false
        #expect(InactiveRuleReasons.reasons(for: stored, in: store.repository) == [tr("the network filter is off"), tr("it has expired")])
        let expected = String(format: tr("Inactive because %@."), "the network filter is off, it has expired")
        #expect(InactiveRuleReasons.sentence(for: stored, in: store.repository) == expected)
    }

    @Test("an active rule has no reason and the sentence never ends empty")
    func activeRuleHasNoReasonAndTheSentenceNeverEndsEmpty() throws {
        let store = makeStore()
        let rule = try store.add(domainRule())
        #expect(InactiveRuleReasons.reasons(for: rule, in: store.repository).isEmpty)
        #expect(InactiveRuleReasons.sentence(for: rule, in: store.repository) == tr("Inactive."))
    }
}
