import PolicyCore
import PortsTestSupport
import XCTest
@testable import OpenConnectionKit

/// What the Rules screen asks of the rules, moved out of the view: the list, its texts and the composed actions.
@MainActor final class RulesScreenModelTests: XCTestCase {
    private func allow(_ id: String, path: String = "/bin/x") -> Rule {
        var r = Rule(id: id, action: .allow, destination: Destination(.domain, id + ".example.com"))
        r.process = IdentityPattern(path: path)
        return r
    }
    private func rows(_ graph: AppGraph, item: RuleSidebarItem = .all, search: String = "", query: RuleListQuery? = nil) -> [RuleRow] {
        graph.rulesScreen.rows(item: item, search: search, changeKind: .all, unusedPeriod: .month, query: query ?? RuleListQuery(item: item))
    }
    /// Counts how many times the simulation re-evaluates its one flow.
    private func countingRefreshes(_ graph: AppGraph) -> () -> Int {
        graph.simulation.simulate()
        var count = 0
        graph.simulation.onDecision = { _, _ in count += 1 }
        return { count }
    }

    func testTheListRunsTheQueryThenTheFilterThenTheRows() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        try graph.store.repository.add(allow("a"), approved: true)
        var denying = allow("b")
        denying.action = .deny
        try graph.store.repository.add(denying, approved: true)
        XCTAssertEqual(rows(graph).count, 2)
        XCTAssertEqual(rows(graph, search: "b.example").map(\.id), ["b"])
        var query = RuleListQuery(item: .all)
        query.filter.verdicts = [.deny]
        XCTAssertEqual(rows(graph, query: query).map(\.id), ["b"])
        XCTAssertTrue(rows(graph).allSatisfy { $0.meta.approved })
    }
    func testTheRowsNameTheirGroupAndProfile() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        let group = try graph.store.repository.addGroup(name: "Group")
        try graph.store.repository.addProfile(Profile(id: "p", name: "Work"))
        var r = allow("a")
        r.groupID = group.id
        r.profileID = "p"
        try graph.store.repository.add(r, approved: true)
        let row = try XCTUnwrap(rows(graph, item: .group(group.id)).first)
        XCTAssertEqual(row.groupName, "Group")
        XCTAssertEqual(row.profileName, "Work")
    }
    func testTheCurrentUserIsAnInput() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        let screen = RulesScreenModel(
            repository: graph.store.repository, settings: graph.store.settingsStore, simulation: graph.simulation, controls: graph.controls, currentUserID: 777)
        var mine = allow("mine")
        mine.userID = 777
        try graph.store.repository.add(mine, approved: true)
        var query = RuleListQuery(item: .all)
        query.filter.owners = [.me]
        XCTAssertEqual(screen.rows(item: .all, search: "", changeKind: .all, unusedPeriod: .month, query: query).map(\.id), ["mine"])
    }
    func testAListIsTitledByItsGroupOrProfile() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        let screen = graph.rulesScreen
        let group = try graph.store.repository.addGroup(name: "Group")
        try graph.store.repository.addProfile(Profile(id: "p", name: "Work"))
        XCTAssertEqual(screen.title(.group(group.id)), "Group")
        XCTAssertEqual(screen.title(.profile("p")), "Work")
        XCTAssertEqual(screen.title(.profile(nil)), tr("Effective in all profiles"))
        XCTAssertEqual(screen.title(.active), RuleSidebarItem.active.title)
        XCTAssertEqual(screen.headerTitle(.active), tr("Active Rules"))
        XCTAssertEqual(screen.headerTitle(.group(group.id)), "Group")
    }
    func testControlsShowWhereTheListHasSomethingToDo() {
        let table: [(RuleSidebarItem, Int, Bool)] = [
            (.all, 5, false), (.recentChanges, 0, true), (.blocklist("x"), 0, true), (.unapproved, 0, false), (.unapproved, 1, true), (.temporary, 1, true),
            (.maintenance(.unused), 0, true), (.maintenance(.redundant), 0, false), (.maintenance(.redundant), 1, true),
            (.maintenance(.noIdentityCheck), 1, false),
            (.suggestion(.alertTimeout), 0, false), (.suggestion(.alertTimeout), 1, true)
        ]
        for (item, count, expected) in table { XCTAssertEqual(item.hasControls(count: count), expected, "\(item) with \(count)") }
    }
    func testListsOrderedByDateShowThatDate() {
        var meta = RuleMetadata(createdAt: Date(timeIntervalSince1970: 1))
        meta.modifiedAt = Date(timeIntervalSince1970: 2)
        meta.lastUsedAt = Date(timeIntervalSince1970: 3)
        XCTAssertEqual(RuleSidebarItem.recentlyUsed.listedDate(of: meta), meta.lastUsedAt)
        XCTAssertEqual(RuleSidebarItem.recentChanges.listedDate(of: meta), meta.modifiedAt)
        XCTAssertNil(RuleSidebarItem.all.listedDate(of: meta))
        XCTAssertTrue(RuleSidebarItem.recentlyUsed.isDateOrdered)
        XCTAssertFalse(RuleSidebarItem.denied.isDateOrdered)
    }
    func testEmptyListsSayWhyAndCountsAreWorded() {
        XCTAssertEqual(RuleSidebarItem.unapproved.emptyTitle, tr("Nothing waits for review"))
        XCTAssertEqual(RuleSidebarItem.blocklist("x").emptyHint, tr("Import a file with one server per line."))
        XCTAssertEqual(RuleSidebarItem.all.emptyHint, "")
        XCTAssertEqual(RuleSidebarItem.all.countText(0), tr("No rules"))
        XCTAssertEqual(RuleSidebarItem.all.countText(1), tr("1 rule"))
        XCTAssertEqual(RuleSidebarItem.blocklist("x").countText(1), tr("1 entry"))
        XCTAssertTrue(RuleSidebarItem.blocklist("x").countText(2).hasSuffix(tr("entries")))
    }
    func testNewRulesJoinTheGroupOrProfileOfTheList() {
        XCTAssertEqual(RuleSidebarItem.group("g").groupForNewRule, "g")
        XCTAssertNil(RuleSidebarItem.all.groupForNewRule)
        XCTAssertEqual(RuleSidebarItem.profile("p").profileForNewRule, "p")
        XCTAssertNil(RuleSidebarItem.blocklist("g").profileForNewRule)
    }
    func testActionsApplyToTheSelectionOrTheWholeList() {
        let list = rows(AppGraph.testing(notifier: RecordingNotifier()))
        XCTAssertEqual(RulesScreenModel.targets(selection: ["a"], list: list), ["a"])
        XCTAssertEqual(RulesScreenModel.targets(selection: [], list: list), [])
    }
    func testSelectingApprovesOnlyWhenTheSettingAsks() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        try graph.store.repository.add(allow("a"), approved: false)
        graph.rulesScreen.selectionChanged(["a"])
        XCTAssertFalse(graph.store.metadata(for: "a").approved)
        XCTAssertTrue(graph.rulesScreen.hasUnapproved(["a"]))
        graph.store.settings.advanced.approveRulesAutomatically = true
        graph.rulesScreen.selectionChanged(["a"])
        XCTAssertTrue(graph.store.metadata(for: "a").approved)
        XCTAssertFalse(graph.rulesScreen.hasUnapproved(["a"]))
    }
    func testApproveAndNextMovesThroughTheVisibleRows() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        for id in ["a", "b", "c"] { try graph.store.repository.add(allow(id), approved: false) }
        let screen = graph.rulesScreen
        XCTAssertNil(screen.approveAndNext(selection: [], visible: rows(graph)))
        let visible = rows(graph).filter { $0.id != "b" }
        XCTAssertEqual(screen.approveAndNext(selection: ["a"], visible: visible), ["c"], "b is filtered out")
        XCTAssertTrue(graph.store.metadata(for: "a").approved)
        XCTAssertEqual(screen.approveAndNext(selection: ["c"], visible: visible), [], "nothing left: the selection empties")
    }
    func testTheComposedActionsRefreshTheSimulation() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        for id in ["a", "b", "c", "d"] { try graph.store.repository.add(allow(id), approved: true) }
        let refreshes = countingRefreshes(graph)
        let screen = graph.rulesScreen
        try screen.setEnabled(false, rule: "a")
        XCTAssertEqual(graph.store.rule("a")?.enabled, false)
        XCTAssertEqual(refreshes(), 1)
        try screen.delete(["b"])
        XCTAssertNil(graph.store.rule("b"))
        XCTAssertEqual(refreshes(), 2)
        try screen.makeSuggestedPermanent(["c"])
        XCTAssertEqual(refreshes(), 3)
        screen.ruleEdited()
        XCTAssertEqual(refreshes(), 4)
        try screen.loadExamples()
        XCTAssertGreaterThan(graph.store.rules.count, 2)
        XCTAssertEqual(refreshes(), 5)
    }
    func testAnExpiredRuleBecomesPermanentThroughTheScreen() throws {
        let clock = ManualClock()
        let graph = AppGraph.testing(notifier: RecordingNotifier(), clock: clock)
        var temporary = allow("t")
        temporary.lifetime = Lifetime(.untilDate, deadline: clock.now().addingTimeInterval(60))
        try graph.store.repository.add(temporary, approved: true)
        clock.advance(by: 120)
        XCTAssertEqual(try graph.store.removeExpiredRules(), 1)
        XCTAssertEqual(graph.store.expiredTemporary.map(\.id), ["t"])
        let refreshes = countingRefreshes(graph)
        try graph.rulesScreen.makeExpiredPermanent(["t"])
        XCTAssertTrue(graph.store.expiredTemporary.isEmpty)
        XCTAssertEqual(refreshes(), 1)
    }
    func testAnImportedFileSaysWhatItAddedAndSkipped() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        let list = try graph.store.repository.addGroup(name: "List", isBlocklist: true)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("oc-import-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("one.example.com\ntwo.example.com\n".utf8).write(to: file)
        try graph.rulesScreen.importBlocklist(from: file, into: list.id)
        XCTAssertEqual(graph.controls.notice, "Imported 2 entries.")
    }
}
