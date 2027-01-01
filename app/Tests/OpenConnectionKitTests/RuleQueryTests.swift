import Foundation
import PolicyCore
import PortsTestSupport
import Testing
@testable import OpenConnectionKit

/// What the sidebar lists of the Rules page hold: the views by state, then the group, blocklist, profile and the search.
@MainActor struct RuleQueryTests {
    @Test("a suggested rule is in its own list and in no other")
    func aSuggestedRuleHasItsOwnList() throws {
        let store = makeStore(ManualClock())
        try store.add(domainRule(.allow, id: "mine"))
        try store.repository.add(suggestedRule(), approved: false)
        func ids(_ item: RuleSidebarItem) -> [String] {
            RuleQuery.rules(in: store.repository, item: item, search: "", changeKind: .all).map(\.id)
        }
        #expect(ids(.proposed) == [suggestedRule().id])
        for item in [RuleSidebarItem.all, .active, .recentChanges, .unapproved, .temporary, .denied] {
            #expect(!ids(item).contains(suggestedRule().id), "\(item.id)")
        }
    }

    @Test("the count of a view follows the search")
    func countFollowsTheSearch() throws {
        let store = makeStore(ManualClock())
        try store.add(domainRule(.allow, "one.example", id: "a"))
        try store.add(domainRule(.deny, "two.example", id: "b"))
        #expect(RuleQuery.count(in: store.repository, item: .all) == 2)
        #expect(RuleQuery.count(in: store.repository, item: .all, search: "two") == 1)
        #expect(RuleQuery.count(in: store.repository, item: .denied, search: "one") == 0)
        var several = Rule(id: "c", action: .deny, destination: Destination(.domain))
        several.destination?.values = ["first.example", "second.example", "third.example", "fourth.example"]
        try store.add(several)
        for site in ["first", "second", "third", "Fourth"] {
            #expect(RuleQuery.rules(in: store.repository, item: .all, search: site).map(\.id) == ["c"], "each site of a rule is found")
        }
        #expect(RuleQuery.count(in: store.repository, item: .all, search: "fifth") == 0)
    }

    @Test("each sidebar view lists the rules it names")
    func eachSidebarViewListsTheRulesItNames() throws {
        let clock = ManualClock()
        let store = makeStore(clock)
        try store.add(domainRule(.allow, id: "old"))
        clock.advance(by: 10 * 86_400)
        try store.add(domainRule(.deny, id: "new"))
        var temp = domainRule(.allow, id: "temp")
        temp.lifetime = Lifetime(.untilDate, deadline: clock.now().addingTimeInterval(500))
        try store.add(temp)
        try store.add(domainRule(.allow, id: "review"), approved: false)
        clock.advance(by: 60)
        var changed = store.rule("old")!
        changed.notes = "x"
        try store.update(changed)
        store.recordUse(ruleID: "new")
        func ids(_ item: RuleSidebarItem, search: String = "", kind: RecentChangeKind = .all) -> [String] {
            RuleQuery.rules(in: store.repository, item: item, search: search, changeKind: kind).map(\.id).sorted()
        }
        #expect(ids(.all) == ["new", "old", "review", "temp"])
        #expect(ids(.denied) == ["new"])
        #expect(ids(.temporary) == ["temp"])
        #expect(ids(.unapproved) == ["review"])
        #expect(ids(.recentlyUsed) == ["new"])
        #expect(ids(.recentChanges) == ["new", "old", "review", "temp"])
        #expect(ids(.recentChanges, kind: .modified) == ["old"])
        #expect(ids(.recentChanges, kind: .added) == ["new", "review", "temp"])
        clock.advance(by: 8 * 86_400)
        #expect(ids(.recentlyUsed) == [])
        #expect(ids(.recentChanges) == [])
    }

    @Test("a group, a blocklist, a profile and the search narrow the list")
    func groupBlocklistProfileAndSearchNarrowTheList() throws {
        let store = makeStore()
        let g = try store.addGroup(name: "Services")
        var r = domainRule(.allow, "icloud.com", id: "g1")
        r.groupID = g.id
        try store.add(r)
        try store.importBlocklist(Data("ads.example.net\n".utf8), name: "Ads")
        try store.addProfile(Profile(id: "p", name: "Work"))
        var pr = domainRule(.allow, "work.example.com", process: "/Applications/Slack.app/Contents/MacOS/Slack", id: "p1")
        pr.profileID = "p"
        try store.add(pr)
        #expect(RuleQuery.rules(in: store.repository, item: .all).map(\.id).sorted() == ["g1", "p1"], "blocklist entries stay out of ordinary lists")
        #expect(RuleQuery.rules(in: store.repository, item: .group(g.id)).map(\.id) == ["g1"])
        #expect(RuleQuery.rules(in: store.repository, item: .blocklist(store.blocklists[0].id)).count == 1)
        #expect(RuleQuery.rules(in: store.repository, item: .profile("p")).map(\.id) == ["p1"])
        #expect(RuleQuery.rules(in: store.repository, item: .profile(nil)).map(\.id) == ["g1"])
        #expect(RuleQuery.rules(in: store.repository, item: .all, search: "slack").map(\.id) == ["p1"])
        #expect(RuleQuery.rules(in: store.repository, item: .all, search: "ICLOUD").map(\.id) == ["g1"])
        #expect(RuleQuery.rules(in: store.repository, item: .active).count == 1, "the profile rule waits for its profile")
        try store.repository.setGroupEnabled(false, groupID: g.id)
        #expect(RuleQuery.rules(in: store.repository, item: .active).map(\.id) == [String](), "profile rule inactive without active profile")
    }
}
