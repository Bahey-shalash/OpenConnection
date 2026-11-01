import PortsTestSupport
import XCTest
import PolicyCore
@testable import OpenConnectionKit

@MainActor final class RuleQueryTests: XCTestCase {
    func testSidebarViews() throws {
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
        XCTAssertEqual(ids(.all), ["new", "old", "review", "temp"])
        XCTAssertEqual(ids(.denied), ["new"])
        XCTAssertEqual(ids(.temporary), ["temp"])
        XCTAssertEqual(ids(.unapproved), ["review"])
        XCTAssertEqual(ids(.recentlyUsed), ["new"])
        XCTAssertEqual(ids(.recentChanges), ["new", "old", "review", "temp"])
        XCTAssertEqual(ids(.recentChanges, kind: .modified), ["old"])
        XCTAssertEqual(ids(.recentChanges, kind: .added), ["new", "review", "temp"])
        clock.advance(by: 8 * 86_400)
        XCTAssertEqual(ids(.recentlyUsed), [])
        XCTAssertEqual(ids(.recentChanges), [])
    }
    func testGroupBlocklistProfileAndSearch() throws {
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
        XCTAssertEqual(RuleQuery.rules(in: store.repository, item: .all).map(\.id).sorted(), ["g1", "p1"], "blocklist entries stay out of ordinary lists")
        XCTAssertEqual(RuleQuery.rules(in: store.repository, item: .group(g.id)).map(\.id), ["g1"])
        XCTAssertEqual(RuleQuery.rules(in: store.repository, item: .blocklist(store.blocklists[0].id)).count, 1)
        XCTAssertEqual(RuleQuery.rules(in: store.repository, item: .profile("p")).map(\.id), ["p1"])
        XCTAssertEqual(RuleQuery.rules(in: store.repository, item: .profile(nil)).map(\.id), ["g1"])
        XCTAssertEqual(RuleQuery.rules(in: store.repository, item: .all, search: "slack").map(\.id), ["p1"])
        XCTAssertEqual(RuleQuery.rules(in: store.repository, item: .all, search: "ICLOUD").map(\.id), ["g1"])
        XCTAssertEqual(RuleQuery.rules(in: store.repository, item: .active).count, 1, "the profile rule waits for its profile")
        try store.repository.setGroupEnabled(false, groupID: g.id)
        XCTAssertEqual(RuleQuery.rules(in: store.repository, item: .active).map(\.id), [String](), "profile rule inactive without active profile")
    }
}
