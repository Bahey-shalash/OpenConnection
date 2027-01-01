import Foundation
import PolicyCore
import PolicyWire
import SharedTestSupport
import Testing

@testable import OpenConnectionKit

/// What Delete, Space, Copy and the editor do with the rules that are selected.
extension RulesInteractionTests {
    func actions(_ item: RuleSidebarItem, report: @escaping (String) -> Void = { _ in }) -> RuleActions {
        RuleActions(
            screen: screen, repository: repository, history: graph.history, item: item, report: report, ask: { _ in }, showScope: { _ in })
    }

    @Test("Delete on rules that ran out takes them off the list, and says just that")
    func deletingWhatRanOutIsDismissing() throws {
        var rule = Self.allow("short")
        rule.lifetime = Lifetime(.untilDate, deadline: clock.now().addingTimeInterval(60))
        try repository.add(rule)
        clock.advance(by: 120)
        try graph.store.removeExpiredRules()
        #expect(repository.expiredTemporary.map(\.id) == ["short"])
        actions(.suggestion(.expiredTemporary)).delete(["short"])
        #expect(repository.expiredTemporary.isEmpty)
        #expect(graph.history.said?.text == tr("%lld rules dismissed", count: 1), "it was no rule any more")
        #expect(graph.history.undoName == tr("Dismiss Rules"))
    }

    @Test("Space on one rule says whether it is on now, and a rule that leaves the list is not told twice")
    func spaceSaysWhatItDid() throws {
        try repository.add(Self.allow("d"))
        var heard: [String] = []
        graph.history.speak = { heard.append($0) }
        for _ in 0..<2 { actions(.all).switchOver(["d"], in: screen.list(.all)) }
        #expect(heard == ["Off", "On"])
        actions(.active).switchOver(["d"], in: screen.list(.active))
        #expect(heard.count == 3)
    }

    @Test("of several selected rules that left the list none stays selected, so none is deleted unseen")
    func severalRulesThatLeftTheListAreNotSelected() throws {
        for id in ["d", "e"] { try repository.add(Self.allow(id), approved: false) }
        screen.select(["d", "e"], in: .unapproved)
        repository.approve(ruleIDs: ["d", "e"])
        #expect(screen.selection(.unapproved, list: screen.list(.unapproved)).isEmpty)
    }

    @Test("the one rule in the editor stays selected when it leaves the list")
    func theEditedRuleStaysSelected() throws {
        try repository.add(Self.allow("d"), approved: false)
        screen.select(["d"], in: .unapproved)
        repository.approve(ruleIDs: ["d"])
        #expect(screen.selection(.unapproved, list: screen.list(.unapproved)) == ["d"])
    }

    @Test("copying without a selection leaves the clipboard alone")
    func copyingNothingGivesNothing() {
        let list = screen.list(.all)
        #expect(screen.copied([], list: list) == nil)
        #expect(screen.copied(["a"], list: list)?.contains("a.example.com") == true)
    }

    @Test("an editor that appears after it was asked for still takes the keyboard, once")
    func theEditorRequestWaitsForTheEditor() {
        screen.select(["a"], in: .all)
        screen.openEditor()
        screen.select(["a"], in: .all)
        #expect(screen.takeEditorRequest())
        #expect(!screen.takeEditorRequest())
        screen.openEditor()
        screen.select(["b"], in: .all)
        #expect(!screen.takeEditorRequest(), "another rule was not asked for")
    }

}

/// The same with whole lists and profiles.
extension RulesInteractionTests {
    @Test("sites dropped on a local blocklist join it in one step that can be taken back")
    func droppedSitesJoinALocalList() throws {
        let list = try repository.addGroup(name: "Mine", isBlocklist: true)
        #expect(BlocklistChanges.takesDrops(list.id, repository: repository, mirror: graph.store.mirror))
        actions(.blocklist(list.id)).addSites([.site("one.example.com"), .site("two.example.com"), .app("/bin/a")], toBlocklist: list.id)
        #expect(repository.rules(inGroup: list.id).count == 2)
        #expect(graph.history.said?.offersUndo == true)
        graph.history.undo()
        #expect(repository.rules(inGroup: list.id).isEmpty)
    }

    @Test("text with a site in each line joins a blocklist whole")
    func droppedLinesJoinALocalList() throws {
        let list = try repository.addGroup(name: "Mine", isBlocklist: true)
        actions(.blocklist(list.id)).addSites([try #require(Carried("one.example.com\ntwo.example.com")), .site("three.example.com")], toBlocklist: list.id)
        #expect(repository.rules(inGroup: list.id).count == 3)
    }

    @Test("what a blocklist cannot use of a drop is counted, and a useless file beside good ones takes nothing away")
    func unusablePartsOfADropAreCounted() throws {
        let list = try repository.addGroup(name: "Mine", isBlocklist: true)
        let folder = try scratch.directory()
        let texts = ["one.example.com\nhttps://two.example.com/path only\n", "no name here\n", "three.example.com\n"]
        let files = try texts.enumerated().map { place, text in
            let file = folder.appending(path: "\(place).txt")
            try Data(text.utf8).write(to: file)
            return Carried.file(file)
        }
        var problem: String?
        let actions = actions(.blocklist(list.id), report: { problem = $0 })
        actions.addSites(files, toBlocklist: list.id)
        #expect(Set(repository.rules(inGroup: list.id).compactMap { $0.destination?.value }) == ["one.example.com", "three.example.com"])
        #expect(graph.history.said?.text == ImportNotice.text(imported: 2, rejected: 2) && problem == nil)
        graph.history.undo()
        #expect(repository.rules(inGroup: list.id).isEmpty, "one step")
        actions.addSites([files[1]], toBlocklist: list.id)
        #expect(problem != nil)
    }

    @Test("a list that is read from an address takes no drop")
    func aSubscribedListTakesNoDrop() throws {
        let list = try repository.addGroup(name: "Online", kind: .subscribed, isBlocklist: true, subscriptionURL: "https://example.org/list.txt")
        #expect(!BlocklistChanges.takesDrops(list.id, repository: repository, mirror: graph.store.mirror))
    }

    @Test("removing a list that is loaded only in part, or is very long, is asked about first")
    func removingWithoutAWayBackIsAskedAbout() {
        #expect(BlocklistChanges.noWayBack(entries: 0, notLoaded: 40_000) == .partlyLoaded)
        #expect(BlocklistChanges.noWayBack(entries: ChangeHistory.largest + 1, notLoaded: nil) == .tooLong)
        #expect(BlocklistChanges.noWayBack(entries: 10, notLoaded: nil) == nil)
    }

    @Test("removing a list that the service left out is asked about, and offers no way back")
    func removingAListTheServiceLeftOut() async throws {
        let backend = FakeBackend(groups: [RuleGroup(id: "ads", isBlocklist: true)])
        await backend.setRepairs(StorageRepairs(rules: false, settings: false, emptiedLists: [], afterCrashes: true, pausedLists: ["ads"]))
        await graph.store.attach(backend)
        #expect(BlocklistChanges.noWayBack("ads", repository: repository, mirror: graph.store.mirror) == .partlyLoaded)
        try graph.history.perform("Remove List", saying: "Removed") { try repository.deleteGroup("ads", deleteRules: true) }
        #expect(graph.history.said?.offersUndo == false)
    }

    @Test("taking back a new profile that was turned on removes it and turns the old one on again")
    func takingBackANewProfile() throws {
        let made = try graph.history.perform("New Profile") {
            let profile = try graph.profiles.create(name: "Road", mode: .interactive)
            graph.controls.activateProfile(profile.id)
            return profile
        }
        #expect(repository.activeProfileID == made.id)
        graph.history.undo()
        #expect(repository.profiles.isEmpty)
        #expect(repository.activeProfileID == nil)
    }

    @Test("what is said counts the rules that changed, not the ones that were picked or in the file")
    func onlyWhatChangedIsCounted() throws {
        let group = try repository.addGroup(name: "Work").id
        let profile = try graph.profiles.create(name: "Home", mode: .interactive, networks: []).id
        func said() -> String? { graph.history.said?.text }
        actions(.all).move(["a"], toGroup: group)
        actions(.all).move(["a", "b"], toGroup: group)
        #expect(said() == "1 rules moved to Work")
        actions(.all).move(["a", "b", "c"], toGroup: nil)
        #expect(said() == "2 rules taken out of their group")
        actions(.all).add(["a"], toProfile: profile)
        actions(.all).add(["a", "b", "c"], toProfile: profile)
        #expect(said() == "2 rules added to Home")
        repository.markUnapprovedWhenSeen("b")
        actions(.all).approve(["a", "b", "c"])
        #expect(said() == "1 rules approved")

        let file = [Self.allow("n"), Self.allow("m")].enumerated().map { index, rule in
            var rule = rule
            rule.destination = Destination(.domain, "file\(index).example")
            return rule
        }
        for (rules, strategy, count) in [([file[0]], RuleImportStrategy.retainExisting, 1), (file, .retainExisting, 1), (file, .replaceGroup, 2)] {
            try graph.history.performImport { told in
                _ = try screen.importRules(rules, into: group, named: "", strategy: strategy) { imported in
                    #expect(imported.count == count)
                    told(imported)
                }
            }
        }
        #expect(repository.rules(inGroup: group).count == 2)
    }
}
