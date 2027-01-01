import Foundation
import PolicyCore
import PortsTestSupport
import SharedTestSupport
import Testing

@testable import OpenConnectionKit

/// What the Rules screen asks of the rules, moved out of the view: the list, its titles and the composed actions.
@MainActor struct RulesScreenModelTests {

    private func allow(_ id: String, path: String = "/bin/x") -> Rule {
        var r = Rule(id: id, action: .allow, destination: Destination(.domain, id + ".example.com"))
        r.process = IdentityPattern(path: path)
        return r
    }
    private func rows(_ graph: AppGraph, item: RuleSidebarItem = .all, search: String = "", query: RuleListQuery? = nil) -> [RuleRow] {
        graph.rulesScreen.rows(item: item, search: search, changeKind: .all, unusedPeriod: .month, query: query ?? RuleListQuery(item: item))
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
            repository: graph.store.repository, settings: graph.store.settingsStore, currentUserID: 777)
        var mine = allow("mine")
        mine.userID = 777
        try graph.store.repository.add(mine, approved: true)
        var query = RuleListQuery(item: .all)
        query.filter.owners = [.me]
        #expect(screen.rows(item: .all, search: "", changeKind: .all, unusedPeriod: .month, query: query).map(\.id) == ["mine"])
    }

    @Test("Recent Changes says when its picker hides the changes there are")
    func recentChangesNamesWhatThePickerHides() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        let screen = graph.rulesScreen
        screen.changeKind = .modified
        #expect(screen.hiddenChangesTitle(.recentChanges) == nil, "nothing changed at all")
        try graph.store.repository.add(allow("new"), approved: true)
        #expect(screen.list(.recentChanges).isEmpty)
        #expect(screen.hiddenChangesTitle(.recentChanges) == "No rule was modified this week")
        #expect(screen.hiddenChangesTitle(.all) == nil)
        screen.changeKind = .all
        #expect(screen.hiddenChangesTitle(.recentChanges) == nil)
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

    @Test("an import offers Undo for its own step only, never for the one before")
    func importOffersUndoForItsOwnStepOnly() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        let (history, repository) = (graph.history, graph.store.repository)
        try repository.add(allow("a"), approved: true)
        try history.perform("Delete Rule", saying: "Rule deleted") { try repository.delete(ruleIDs: ["a"]) }
        history.performImport { told in told(.init(count: 1, notes: ["Note."])) }
        #expect(history.said?.text == "1 rules imported. Note.")
        #expect(history.said?.offersUndo == false, "the file changed nothing: Undo would bring back the deleted rule")
        try history.performImport { told in
            _ = try repository.addGroup(name: "Office")
            told(.init(count: 1, notes: ["Note."]))
        }
        #expect(history.said?.offersUndo == true)
    }

    /// The rules of the file live in another group, so the first import makes copies with identifiers of their own.
    @Test(
        "the same file imported again into another group brings nothing, and the message says so",
        arguments: [true, false])
    func theSameFileAgainBringsNothing(replacing: Bool) throws {
        let strategy = replacing ? RuleImportStrategy.replaceGroup : .preferImported
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        let (history, repository) = (graph.history, graph.store.repository)
        let (work, copy) = (try repository.addGroup(name: "Work").id, try repository.addGroup(name: "Copy").id)
        var file = [allow("a"), allow("stray")]
        file[0].groupID = work
        file[1].groupID = work
        file[1].destination = Destination(.domain, "stray.example")
        try repository.add(file, approved: true)
        file[1].profileID = "gone"
        func importFile() throws {
            try history.performImport { told in
                _ = try graph.rulesScreen.importRules(file, into: copy, named: "", strategy: strategy, told: told)
            }
        }
        try importFile()
        #expect(history.said?.text == "2 rules imported")
        func copies() -> [Rule] { repository.rules(inGroup: copy).sorted { $0.id < $1.id } }
        let first = copies()
        try importFile()
        #expect(history.said?.text == "Nothing new was imported.")
        #expect(history.said?.offersUndo == false)
        #expect(copies() == first, "the same rules under the same identifiers")
        // What the file says differently is brought, under the identifier the copy has.
        file[0].enabled = false
        try importFile()
        #expect(history.said?.text == (replacing ? "2 rules imported" : "1 rules imported"))
        #expect(copies().map(\.id) == first.map(\.id))
    }

    @Test("approve and next approves every selected rule, and only those")
    func approveAndNextApprovesEverySelectedRule() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        for id in ["a", "b", "c", "d"] { try graph.store.repository.add(allow(id), approved: false) }
        let next = graph.rulesScreen.approveAndNext(selection: ["a", "b", "c"], visible: rows(graph))
        for id in ["a", "b", "c"] { #expect(graph.store.metadata(for: id).approved, "\(id) was selected") }
        #expect(!graph.store.metadata(for: "d").approved)
        #expect(next == ["d"])
    }

    @Test("switching on and making permanent count and mark only the rules that change")
    func onlyTheRulesThatChangeCountAsModified() throws {
        let clock = ManualClock()
        let graph = AppGraph.testing(notifier: RecordingNotifier(), clock: clock)
        let repository = graph.store.repository
        var off = allow("off")
        off.enabled = false
        var timed = allow("timed")
        timed.lifetime = Lifetime(.untilDate, deadline: clock.now().addingTimeInterval(3_600))
        for rule in [allow("a"), off, timed] { try repository.add(rule, approved: true) }
        let untouched = repository.metadata(for: "a").modifiedAt
        clock.advance(by: 60)
        let actions = RuleActions(
            screen: graph.rulesScreen, repository: repository, history: graph.history, item: .all, report: { _ in }, ask: { _ in }, showScope: { _ in })
        actions.setEnabled(true, ["a", "off"])
        #expect(graph.history.said?.text == "1 rules turned on")
        #expect(repository.rule("off")?.enabled != false)
        #expect(repository.metadata(for: "off").modifiedAt != untouched)
        actions.makePermanent(["a", "timed"])
        #expect(graph.history.said?.text == "1 rules made permanent")
        #expect(repository.rule("timed")?.lifetime == nil)
        #expect(repository.metadata(for: "timed").modifiedAt != untouched)
        #expect(repository.metadata(for: "a").modifiedAt == untouched)
    }

    /// The menu of every rule had it, and said "0 rules made permanent".
    @Test("only rules with one among them that ends by itself can be made permanent")
    func onlyTemporaryRulesCanBeMadePermanent() throws {
        let clock = ManualClock()
        let graph = AppGraph.testing(clock: clock)
        var timed = allow("timed")
        timed.lifetime = Lifetime(.untilDate, deadline: clock.now().addingTimeInterval(3_600))
        for rule in [allow("a"), timed] { try graph.store.repository.add(rule, approved: true) }
        #expect(!graph.rulesScreen.hasTemporary(["a"]))
        #expect(graph.rulesScreen.hasTemporary(["timed"]))
        #expect(graph.rulesScreen.hasTemporary(["a", "timed"]))
        try graph.store.repository.makePermanent(ruleIDs: ["timed"])
        #expect(!graph.rulesScreen.hasTemporary(["a", "timed"]))
    }

    @Test("the composed actions change the rules")
    func composedActionsChangeTheRules() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        for id in ["a", "b", "c", "d"] { try graph.store.repository.add(allow(id), approved: true) }
        let screen = graph.rulesScreen
        try screen.setEnabled(false, rule: "a")
        #expect(graph.store.rule("a")?.enabled == false)
        try screen.delete(["b"])
        #expect(graph.store.rule("b") == nil)
        try screen.makeSuggestedPermanent(["c"])
        #expect(graph.store.rule("c")?.lifetime == nil)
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
        try graph.rulesScreen.makeExpiredPermanent(["t"])
        #expect(graph.store.expiredTemporary.isEmpty)
    }

    @Test("an expired rule comes back without its deleted group, and switched off without its deleted profile")
    func expiredRuleOutlivesItsGroupAndProfile() throws {
        let clock = ManualClock()
        let graph = AppGraph.testing(notifier: RecordingNotifier(), clock: clock)
        let repository = graph.store.repository
        let group = try repository.addGroup(name: "Work").id
        for name in ["gone", "kept"] { try repository.addProfile(Profile(id: name, name: name)) }
        var rules = ["grouped", "stray", "kept"].map { allow($0) }
        for index in rules.indices { rules[index].lifetime = Lifetime(.untilDate, deadline: clock.now().addingTimeInterval(60)) }
        (rules[0].groupID, rules[1].profileID, rules[2].profileID) = (group, "gone", "kept")
        try repository.add(rules, approved: true)
        clock.advance(by: 120)
        #expect(try graph.store.removeExpiredRules() == 3)
        try repository.deleteGroup(group, deleteRules: true)
        try repository.deleteProfile("gone", deleteRules: true)
        let actions = RuleActions(
            screen: graph.rulesScreen, repository: repository, history: graph.history, item: .suggestion(.expiredTemporary), report: { Issue.record("\($0)") },
            ask: { _ in }, showScope: { _ in })
        actions.makePermanent(["grouped"])
        #expect(graph.history.said?.text == "1 rules made permanent")
        #expect(repository.rules.first?.enabled != false, "it holds for everything it held for")
        #expect(repository.rules.first?.groupID == nil)
        actions.makePermanent(["stray", "kept"])
        #expect(graph.history.said?.text == "2 rules made permanent. Switched off, because their profile no longer exists: 1.")
        #expect(repository.rules.map(\.enabled) == [rules[0].enabled, false, rules[2].enabled], "the stray one does not hold for every profile")
        #expect(repository.rules.map(\.profileID) == [nil, nil, "kept"])
    }

    /// It held nowhere, or not everywhere, while its group was there.
    @Test("an expired rule of a deleted group that was off comes back switched off, and the message says so", arguments: [true, false])
    func expiredRuleOfASwitchedOffGroupStaysOff(inOneProfile: Bool) throws {
        let clock = ManualClock()
        let graph = AppGraph.testing(notifier: RecordingNotifier(), clock: clock)
        let repository = graph.store.repository
        let group = try repository.addGroup(name: "Work").id
        try repository.addProfile(Profile(id: "home", name: "Home"))
        var rule = allow("t")
        (rule.groupID, rule.lifetime) = (group, Lifetime(.untilDate, deadline: clock.now().addingTimeInterval(60)))
        try repository.add(rule, approved: true)
        if inOneProfile { try repository.setGroup(group, disabled: true, inProfile: "home") } else { try repository.setGroupEnabled(false, groupID: group) }
        clock.advance(by: 120)
        #expect(try graph.store.removeExpiredRules() == 1)
        try repository.deleteGroup(group, deleteRules: true)
        let actions = RuleActions(
            screen: graph.rulesScreen, repository: repository, history: graph.history, item: .suggestion(.expiredTemporary), report: { Issue.record("\($0)") },
            ask: { _ in }, showScope: { _ in })
        actions.makePermanent(["t"])
        let back = try #require(repository.rules.first)
        #expect(back.groupID == nil && back.enabled == false && !repository.metadata(for: back.id).approved)
        #expect(graph.history.said?.text == "1 rules made permanent. Switched off, because their rule group no longer exists: 1.")
    }

    @Test("Undo after deleting a group that was on gives its expired rules back to it")
    func undoGivesTheGroupItsExpiredRules() throws {
        let clock = ManualClock()
        let graph = AppGraph.testing(notifier: RecordingNotifier(), clock: clock)
        let repository = graph.store.repository
        let group = try repository.addGroup(name: "Work").id
        var rule = allow("t")
        (rule.groupID, rule.lifetime) = (group, Lifetime(.untilDate, deadline: clock.now().addingTimeInterval(60)))
        try repository.add(rule, approved: true)
        clock.advance(by: 120)
        _ = try graph.store.removeExpiredRules()
        try graph.history.perform("Delete Group") { try repository.deleteGroup(group, deleteRules: true) }
        #expect(repository.expiredTemporary.map(\.groupID) == [nil])
        graph.history.undo()
        #expect(repository.expiredTemporary.map(\.groupID) == [group])
    }
}
