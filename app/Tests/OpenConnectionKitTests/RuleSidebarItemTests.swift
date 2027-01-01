import Foundation
import PolicyCore
import Testing

@testable import OpenConnectionKit

/// What a list of the Rules sidebar says and offers: its controls, date, empty text and counts, and where a new rule goes.
struct RuleSidebarItemTests {
    @Test(
        "a list shows its controls where it has something to do",
        arguments: [
            (RuleSidebarItem.all, 5, false), (.recentChanges, 0, true), (.blocklist("x"), 0, true), (.unapproved, 0, false), (.unapproved, 1, true),
            (.temporary, 1, true), (.maintenance(.unused), 0, true), (.maintenance(.redundant), 0, false), (.maintenance(.redundant), 1, true),
            (.maintenance(.noIdentityCheck), 1, false), (.suggestion(.alertTimeout), 0, false), (.suggestion(.alertTimeout), 1, true)
        ])
    func listShowsItsControlsWhereItHasSomethingToDo(item: RuleSidebarItem, count: Int, expected: Bool) {
        #expect(item.hasControls(count: count) == expected, "\(item) with \(count)")
    }

    @Test("every view of all rules has a capsule or an entry in the More menu")
    func everyViewIsReachable() {
        let reachable = RuleSidebarItem.everyday + RuleSidebarItem.furtherViews
        #expect(Set(reachable) == [.all, .active, .denied, .temporary, .recentlyUsed, .recentChanges, .unapproved])
        #expect(reachable.count == Set(reachable).count, "nothing is offered twice")
    }

    @Test("a list ordered by date shows that date")
    func listOrderedByDateShowsThatDate() {
        var meta = RuleMetadata(createdAt: Date(timeIntervalSince1970: 1))
        meta.modifiedAt = Date(timeIntervalSince1970: 2)
        meta.lastUsedAt = Date(timeIntervalSince1970: 3)
        #expect(RuleSidebarItem.recentlyUsed.listedDate(of: meta) == meta.lastUsedAt)
        #expect(RuleSidebarItem.recentChanges.listedDate(of: meta) == meta.modifiedAt)
        #expect(RuleSidebarItem.all.listedDate(of: meta) == nil)
        #expect(RuleSidebarItem.recentlyUsed.isDateOrdered)
        #expect(!RuleSidebarItem.denied.isDateOrdered)
    }

    @Test("an empty list says why and the counts are worded")
    func emptyListSaysWhyAndTheCountsAreWorded() {
        #expect(RuleSidebarItem.unapproved.emptyTitle == tr("Nothing waits for review"))
        #expect(RuleSidebarItem.blocklist("x").emptyHint == tr("Import a file with one site per line."))
        #expect(RuleSidebarItem.all.emptyHint == "")
        #expect(RuleSidebarItem.all.countText(0) == tr("No rules"))
        #expect(RuleSidebarItem.all.countText(1) == tr("1 rule"))
        #expect(RuleSidebarItem.blocklist("x").countText(1) == tr("1 entry"))
        #expect(RuleSidebarItem.blocklist("x").countText(2).hasSuffix(tr("entries")))
    }

    @Test("the empty list of new rules names the rules that wait there, not every answer")
    func emptyListOfNewRulesNamesWhatWaits() {
        let setting = AppSettings().advanced.markNewRulesUnapproved
        func waits(automatic: Bool) -> Bool {
            LifetimeOption.alertOptions.contains { lifetime in
                var choice = AlertChoice()
                choice.lifetime = lifetime
                return !AlertRuleBuilder.approval(for: choice, automatic: automatic, markNewRulesUnapproved: setting)
            }
        }
        #expect(!waits(automatic: false), "a rule from the person's own answer is approved")
        #expect(waits(automatic: true))
        let hint = RuleSidebarItem.unapproved.emptyHint
        #expect(!hint.contains("from your answers"))
        #expect(hint.contains("nobody answered"))
    }

    @Test("new rules join the group or profile of the list")
    func newRulesJoinTheGroupOrProfileOfTheList() {
        #expect(RuleSidebarItem.group("g").groupForNewRule == "g")
        #expect(RuleSidebarItem.all.groupForNewRule == nil)
        #expect(RuleSidebarItem.profile("p").profileForNewRule == "p")
        #expect(RuleSidebarItem.blocklist("g").profileForNewRule == nil)
    }
}
