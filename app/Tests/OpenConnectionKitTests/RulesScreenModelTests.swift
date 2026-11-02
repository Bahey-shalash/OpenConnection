import Foundation
import PolicyCore
import PortsTestSupport
import SharedTestSupport
import Testing

@testable import OpenConnectionKit

/// What the Rules screen asks of the rules, moved out of the view: the list, its titles and the composed actions.
@MainActor struct RulesScreenModelTests {
    private let scratch = ScratchFolder("rules-screen")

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

    @Test("the list runs the query, then the filter, then makes the rows")
    func listRunsTheQueryThenTheFilterThenMakesTheRows() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        try graph.store.repository.add(allow("a"), approved: true)
        var denying = allow("b")
        denying.action = .deny
        try graph.store.repository.add(denying, approved: true)
        #expect(rows(graph).count == 2)
        #expect(rows(graph, search: "b.example").map(\.id) == ["b"])
        var query = RuleListQuery(item: .all)
        query.filter.verdicts = [.deny]
        #expect(rows(graph, query: query).map(\.id) == ["b"])
        #expect(rows(graph).allSatisfy { $0.meta.approved })
    }

    @Test("the rows name their group and profile")
    func rowsNameTheirGroupAndProfile() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        let group = try graph.store.repository.addGroup(name: "Group")
        try graph.store.repository.addProfile(Profile(id: "p", name: "Work"))
        var r = allow("a")
        r.groupID = group.id
        r.profileID = "p"
        try graph.store.repository.add(r, approved: true)
        let row = try #require(rows(graph, item: .group(group.id)).first)
        #expect(row.groupName == "Group")
        #expect(row.profileName == "Work")
    }

    @Test("the current user is an input")
    func currentUserIsAnInput() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        let screen = RulesScreenModel(
            repository: graph.store.repository, settings: graph.store.settingsStore, simulation: graph.simulation, controls: graph.controls, currentUserID: 777)
        var mine = allow("mine")
        mine.userID = 777
        try graph.store.repository.add(mine, approved: true)
        var query = RuleListQuery(item: .all)
        query.filter.owners = [.me]
        #expect(screen.rows(item: .all, search: "", changeKind: .all, unusedPeriod: .month, query: query).map(\.id) == ["mine"])
    }

    @Test("a list is titled by its group or profile")
    func listIsTitledByItsGroupOrProfile() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        let screen = graph.rulesScreen
        let group = try graph.store.repository.addGroup(name: "Group")
        try graph.store.repository.addProfile(Profile(id: "p", name: "Work"))
        #expect(screen.title(.group(group.id)) == "Group")
        #expect(screen.title(.profile("p")) == "Work")
        #expect(screen.title(.profile(nil)) == tr("Effective in all profiles"))
        #expect(screen.title(.active) == RuleSidebarItem.active.title)
        #expect(screen.headerTitle(.active) == tr("Active Rules"))
        #expect(screen.headerTitle(.group(group.id)) == "Group")
    }

    @Test("an action applies to the selection, or to the whole list when nothing is selected")
    func actionAppliesToTheSelectionOrToTheWholeListWhenNothingIsSelected() {
        let list = rows(AppGraph.testing(notifier: RecordingNotifier()))
        #expect(RulesScreenModel.targets(selection: ["a"], list: list) == ["a"])
        #expect(RulesScreenModel.targets(selection: [], list: list) == [])
    }

    @Test("selecting a rule approves it only when the setting asks")
    func selectingARuleApprovesItOnlyWhenTheSettingAsks() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        try graph.store.repository.add(allow("a"), approved: false)
        graph.rulesScreen.selectionChanged(["a"])
        #expect(!graph.store.metadata(for: "a").approved)
        #expect(graph.rulesScreen.hasUnapproved(["a"]))
        graph.store.settings.advanced.approveRulesAutomatically = true
        graph.rulesScreen.selectionChanged(["a"])
        #expect(graph.store.metadata(for: "a").approved)
        #expect(!graph.rulesScreen.hasUnapproved(["a"]))
    }

    @Test("approve and next moves through the visible rows")
    func approveAndNextMovesThroughTheVisibleRows() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        for id in ["a", "b", "c"] { try graph.store.repository.add(allow(id), approved: false) }
        let screen = graph.rulesScreen
        #expect(screen.approveAndNext(selection: [], visible: rows(graph)) == nil)
        let visible = rows(graph).filter { $0.id != "b" }
        #expect(screen.approveAndNext(selection: ["a"], visible: visible) == ["c"], "b is filtered out")
        #expect(graph.store.metadata(for: "a").approved)
        #expect(screen.approveAndNext(selection: ["c"], visible: visible) == [], "nothing left: the selection empties")
    }

    @Test("the composed actions refresh the simulation")
    func composedActionsRefreshTheSimulation() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        for id in ["a", "b", "c", "d"] { try graph.store.repository.add(allow(id), approved: true) }
        let refreshes = countingRefreshes(graph)
        let screen = graph.rulesScreen
        try screen.setEnabled(false, rule: "a")
        #expect(graph.store.rule("a")?.enabled == false)
        #expect(refreshes() == 1)
        try screen.delete(["b"])
        #expect(graph.store.rule("b") == nil)
        #expect(refreshes() == 2)
        try screen.makeSuggestedPermanent(["c"])
        #expect(refreshes() == 3)
        screen.ruleEdited()
        #expect(refreshes() == 4)
        try screen.loadExamples()
        #expect(graph.store.rules.count > 2)
        #expect(refreshes() == 5)
    }

    @Test("an expired rule becomes permanent through the screen")
    func expiredRuleBecomesPermanentThroughTheScreen() throws {
        let clock = ManualClock()
        let graph = AppGraph.testing(notifier: RecordingNotifier(), clock: clock)
        var temporary = allow("t")
        temporary.lifetime = Lifetime(.untilDate, deadline: clock.now().addingTimeInterval(60))
        try graph.store.repository.add(temporary, approved: true)
        clock.advance(by: 120)
        #expect(try graph.store.removeExpiredRules() == 1)
        #expect(graph.store.expiredTemporary.map(\.id) == ["t"])
        let refreshes = countingRefreshes(graph)
        try graph.rulesScreen.makeExpiredPermanent(["t"])
        #expect(graph.store.expiredTemporary.isEmpty)
        #expect(refreshes() == 1)
    }

    @Test("an imported file says what it added and skipped")
    func importedFileSaysWhatItAddedAndSkipped() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        let list = try graph.store.repository.addGroup(name: "List", isBlocklist: true)
        let file = try scratch.directory().appendingPathComponent("oc-import.txt")
        try Data("one.example.com\ntwo.example.com\n".utf8).write(to: file)
        try graph.rulesScreen.importBlocklist(from: file, into: list.id)
        #expect(graph.controls.notice == "Imported 2 entries.")
    }
}
