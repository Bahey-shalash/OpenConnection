import Clocks
import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import SharedTestSupport
import Testing

@testable import OpenConnectionKit

/// What the Rules screen remembers, and what it does with a change: half-edited rules, what is selected, drops and undo.
@MainActor struct RulesInteractionTests {
    private let clock = ManualClock()
    private let scratch = ScratchFolder("rules-interaction")
    private let graph: AppGraph
    private var screen: RulesScreenModel { graph.rulesScreen }
    private var repository: RuleRepository { graph.store.repository }

    init() throws {
        graph = AppGraph.testing(notifier: RecordingNotifier(), clock: clock)
        for id in ["a", "b", "c"] { try graph.store.repository.add(Self.allow(id), approved: true) }
    }
    private static func allow(_ id: String) -> Rule {
        var r = Rule(id: id, action: .allow, destination: Destination(.domain, id + ".example.com"))
        r.process = IdentityPattern(path: "/bin/" + id)
        return r
    }
    private func rule(_ id: String) throws -> Rule { try #require(repository.rule(id)) }

    @Test("a half-edited rule is still there after a look at another one")
    func halfEditedRuleIsStillThere() throws {
        var draft = screen.draft(for: try rule("a"))
        #expect(!screen.hasDraft("a"))
        draft.notes = "typed"
        screen.keep(draft, for: try rule("a"))
        _ = screen.draft(for: try rule("b"))
        #expect(screen.hasDraft("a"))
        #expect(!screen.hasDraft("b"))
        clock.advance(by: 600)
        #expect(screen.draft(for: try rule("a")).notes == "typed")
        screen.discardDraft("a")
        #expect(screen.draft(for: try rule("a")).notes == "")
    }

    @Test("typing back what was there leaves nothing to save")
    func typingBackWhatWasThereLeavesNothingToSave() throws {
        var draft = screen.draft(for: try rule("a"))
        draft.notes = "typed"
        screen.keep(draft, for: try rule("a"))
        clock.advance(by: 60)
        draft.notes = ""
        screen.keep(draft, for: try rule("a"))
        #expect(!screen.hasDraft("a"))
    }

    @Test("switching a rule in the list keeps what was typed, and saving keeps the switch")
    func switchingARuleKeepsWhatWasTyped() throws {
        var draft = screen.draft(for: try rule("a"))
        draft.notes = "typed"
        screen.keep(draft, for: try rule("a"))
        try screen.setEnabled(false, rule: "a")
        let now = screen.draft(for: try rule("a"))
        #expect(now.notes == "typed")
        #expect(!now.enabled)
        try screen.save(now, isNew: false)
        #expect(try rule("a").notes == "typed")
        #expect(try rule("a").enabled == false)
        #expect(!screen.hasDraft("a"))
    }

    @Test("a filter and a search stay when the person goes to another list and back")
    func filterAndSearchStay() {
        var query = screen.query(.all)
        query.filter.verdicts = [.deny]
        screen.setQuery(query, for: .all)
        screen.search = "b"
        #expect(screen.query(.denied).filter.verdicts.isEmpty)
        #expect(screen.query(.all).filter.verdicts == [.deny])
        #expect(screen.search == "b")
    }

    @Test("what a search hides is not selected, so nothing is done to it")
    func whatASearchHidesIsNotSelected() {
        screen.select(["a", "b"], in: .all)
        screen.search = "b.example"
        #expect(screen.selection(.all, list: screen.list(.all)) == ["b"])
        screen.search = ""
        #expect(screen.selection(.all, list: screen.list(.all)) == ["a", "b"])
    }

    @Test("a rule that ran out is not left picked in the list it went from")
    func aRuleThatRanOutIsNotLeftPicked() throws {
        var rule = Self.allow("t")
        rule.lifetime = Lifetime(.untilDate, deadline: clock.now().addingTimeInterval(60))
        try repository.add(rule, approved: true)
        let expired = RuleSidebarItem.suggestion(.expiredTemporary)
        screen.select(["t"], in: .all)
        clock.advance(by: 61)
        #expect(try graph.store.removeExpiredRules() == 1)
        try #require(repository.expiredTemporary.map(\.id) == ["t"])
        #expect(screen.selection(.all, list: screen.list(.all)) == [], "Delete would do nothing to it here")
        screen.select(["t"], in: expired)
        #expect(screen.selection(expired, list: screen.list(expired)) == ["t"])
    }

    @Test("a rule that is approved already is not said to be approved again")
    func nothingIsApprovedTwice() {
        repository.markUnapprovedWhenSeen("a")
        actions(.unapproved).approve(["a"])
        #expect(graph.history.said?.text == tr("%lld rules approved", count: 1))
        graph.history.hush()
        #expect(!screen.hasUnapproved(["a"]), "the button is off")
        actions(.unapproved).approve(["a"])
        #expect(graph.history.said == nil)
    }

    @Test("a new rule is selected and scrolled to, and a filter that hides it is cleared")
    func newRuleIsRevealed() {
        #expect(screen.reveal("b", in: .all) == .shown)
        #expect(screen.scrollTarget == "b")
        screen.search = "a.example"
        #expect(screen.reveal("c", in: .all) == .cleared)
        #expect(screen.search == "")
        #expect(screen.selection(.all, list: screen.list(.all)) == ["c"])
        screen.search = "a.example"
        #expect(screen.reveal("c", in: .denied) == .elsewhere)
        #expect(screen.search == "a.example", "nothing is cleared for a list that cannot show it")
    }

    @Test("after deleting, the neighbour is selected")
    func neighbourIsSelectedAfterDeleting() throws {
        #expect(RulesScreenModel.neighbour(of: ["b"], in: ["a", "b", "c"]) == "c")
        #expect(RulesScreenModel.neighbour(of: ["c"], in: ["a", "b", "c"]) == "b")
        #expect(RulesScreenModel.neighbour(of: ["a", "b", "c"], in: ["a", "b", "c"]) == nil)
        try screen.remove(["b"], from: .all)
        #expect(screen.selection(.all, list: screen.list(.all)) == ["c"])
    }

    @Test("dragging a selected row carries the whole selection, another row only itself")
    func draggingCarriesTheSelection() throws {
        let list = screen.list(.all)
        let first = try #require(list.first)
        #expect(screen.carried(first, selection: ["a", "c"], list: list).ruleIDs == ["a", "c"])
        #expect(screen.carried(first, selection: ["b"], list: list).ruleIDs == ["a"])
    }

    @Test("rules move to a group and a profile in one step that can be taken back")
    func rulesMoveToAGroupAndBack() throws {
        let group = try repository.addGroup(name: "Work")
        try repository.addProfile(Profile(id: "p", name: "Home"))
        try graph.history.perform("Move to Group") { try screen.move(["a", "b"], toGroup: group.id) }
        try graph.history.perform("Add to Profile") { try screen.add(["a"], toProfile: "p") }
        #expect(try rule("a").groupID == group.id)
        #expect(try rule("a").profileID == "p")
        graph.history.undo()
        graph.history.undo()
        #expect(try rule("a").groupID == nil)
        #expect(try rule("b").groupID == nil)
    }

    @Test("an entry of a blocklist is not moved out of its list")
    func blocklistEntryStaysInItsList() throws {
        let list = try repository.addGroup(name: "List", isBlocklist: true)
        let entry = try repository.importBlocklist(Data("ads.example.com\n".utf8), name: "List", into: list.id)
        let id = try #require(repository.rules(inGroup: entry.group.id).first?.id)
        try screen.move([id], toGroup: nil)
        #expect(try rule(id).groupID == list.id)
    }

    @Test("a dismissed expired rule comes back with Undo")
    func dismissedExpiredRuleComesBack() throws {
        var temporary = Self.allow("t")
        temporary.lifetime = Lifetime(.untilDate, deadline: clock.now().addingTimeInterval(60))
        try repository.add(temporary, approved: true)
        clock.advance(by: 120)
        _ = try repository.removeExpiredRules()
        try graph.history.perform("Dismiss Rules") { try screen.remove(["t"], from: .suggestion(.expiredTemporary)) }
        #expect(repository.expiredTemporary.isEmpty)
        graph.history.undo()
        #expect(repository.expiredTemporary.map(\.id) == ["t"])
        #expect(
            screen.list(.suggestion(.expiredTemporary)).map { $0.spokenFacts(owner: "Me", showGroup: true) } == [["Expired"]],
            "neither active nor off, and said once")
        try graph.history.perform("Make Permanent") { try screen.makeExpiredPermanent(["t"]) }
        graph.history.undo()
        #expect(repository.expiredTemporary.map(\.id) == ["t"])
        #expect(repository.rules.map(\.id) == ["a", "b", "c"])
    }

    @Test("Make Permanent over several expired rules brings them all back")
    func severalExpiredRulesAreMadePermanent() throws {
        for id in ["t", "u"] {
            var temporary = Self.allow(id)
            temporary.lifetime = Lifetime(.untilDate, deadline: clock.now().addingTimeInterval(60))
            try repository.add(temporary, approved: true)
        }
        clock.advance(by: 120)
        _ = try repository.removeExpiredRules()
        actions(.suggestion(.expiredTemporary)).makePermanent(["t", "u"])
        #expect(repository.expiredTemporary.isEmpty)
        #expect(repository.rules.count == 5)
    }

    @Test("after a delete in a sorted list the row below the deleted one is selected")
    func theNeighbourAfterADeleteIsTheOneShown() throws {
        try repository.importBlocklist(Data("a.example\nb.example\nc.example\n".utf8), name: "Ads")
        let item = RuleSidebarItem.blocklist(try #require(repository.blocklists.first?.id))
        screen.blocklistOrder = BlocklistOrder(column: .site, ascending: false)
        let id = { (name: String) in try #require(screen.list(item).first { $0.endpoint == name }?.id) }
        let (b, a) = (try id("b.example"), try id("a.example"))
        actions(item).delete([b])
        #expect(screen.selection(item, list: screen.list(item)) == [a])
    }

    @Test("rules of a number no account here has are taken for the person who imports them, and another account's stay theirs")
    func importedRulesOfAnUnknownUserApplyToTheImporter() throws {
        let group = try graph.store.repository.addGroup(name: "From elsewhere").id
        let me = getuid()
        for (other, exists, owner) in [(me &+ 1, false, me), (me &+ 2, true, me &+ 2)] {
            var rule = Rule(id: "u\(other)", action: .deny, destination: Destination(.domain, "u\(other).example.com"))
            rule.userID = other
            let forAll = Rule(id: "all\(other)", action: .deny, destination: Destination(.domain, "all\(other).example.com"))
            let imported = try repository.importRules([rule, forAll], intoGroup: group, strategy: .retainExisting) { _ in exists }
            #expect(try self.rule(rule.id).userID == owner)
            #expect(try self.rule(forAll.id).userID == nil, "a rule for everybody stays one")
            #expect(imported.notes.count == 1, "it is said which")
        }
    }

    @Test("a dropped app and web address fill in the new rule")
    func droppedAppAndAddressFillTheRule() {
        var draft = RuleDraft(now: clock.now())
        let filled = draft.fill(from: [.app("/usr/bin/curl"), .site("ads.example.com")])
        #expect(filled)
        #expect(draft.process.pattern()?.path == "/usr/bin/curl")
        #expect(draft.destinationKind == .domain)
        #expect(draft.destinationText == "ads.example.com")
        var address = RuleDraft(now: clock.now())
        address.fill(from: [.site("192.0.2.1")])
        #expect(address.destinationKind == .ip)
        let used = address.fill(from: [.rules(["a"], text: "a")])
        #expect(!used)
    }

    @Test("a file of rules is read, any other file is not")
    func fileOfRulesIsRead() throws {
        let folder = try scratch.directory()
        let rules = folder.appendingPathComponent("rules.json")
        let other = folder.appendingPathComponent("other.json")
        let group = try repository.addGroup(name: "Work")
        try screen.move(["a"], toGroup: group.id)
        try repository.exportRules(inGroup: group.id).write(to: rules)
        try Data(#"{"mode":"preview"}"#.utf8).write(to: other)
        #expect(RuleFile.rules(at: rules)?.map(\.id) == ["a"])
        #expect(RuleFile.rules(at: other) == nil)
    }

    @Test("several files dropped on the rules are taken one after the other, and the others are named")
    func severalFilesAreTakenInTurn() {
        let files = ["notes.txt", "one.json", "two.JSON"].map { URL(fileURLWithPath: "/oc-test/" + $0) }
        var drop = RuleFileDrop()
        drop.add(files)
        #expect(drop.next() == files[1])
        #expect(drop.next() == files[2])
        #expect(drop.next() == nil)
        #expect(drop.problem()?.contains("notes.txt") == true)
        #expect(drop.problem() == nil)
    }

    @Test("imported rules go into a new group named after the file, and Undo takes both back")
    func importedRulesGoIntoANewGroup() throws {
        var rule = Self.allow("n")
        rule.process = IdentityPattern(path: "/bin/n")
        let group = try graph.history.perform("Import Rules") { try screen.importRules([rule], into: nil, named: "Office", strategy: .retainExisting) }
        #expect(repository.groupName(group) == "Office")
        #expect(repository.rules(inGroup: group).count == 1)
        graph.history.undo()
        #expect(repository.groups.isEmpty)
        #expect(repository.rules.count == 3)
    }

    @Test("rules that are refused leave no empty group behind")
    func refusedRulesLeaveNoGroup() throws {
        let broken = Rule(id: "n", action: .allow, destination: Destination(.ip, "not an address"))
        #expect(throws: (any Error).self) { try screen.importRules([broken], into: nil, named: "Office", strategy: .retainExisting) }
        #expect(repository.groups.isEmpty)
        #expect(screen.groupNameProblem("Office") == nil)
    }

    @Test("a name that is taken is said while it is typed")
    func takenNameIsSaidWhileTyped() throws {
        let group = try repository.addGroup(name: "Work")
        try repository.addProfile(Profile(id: "p", name: "Home"))
        #expect(screen.groupNameProblem(" work ") != nil)
        #expect(screen.groupNameProblem("work", of: group.id) == nil)
        #expect(screen.groupNameProblem("") == nil)
        #expect(screen.profileNameProblem("HOME") != nil)
        #expect(screen.profileNameProblem("Home", of: "p") == nil)
    }

    @Test("a suggestion taken into use stays a moment, saying so, and then leaves")
    func usedSuggestionStaysAMoment() async throws {
        var suggested = suggestedRule()
        try repository.add(suggested, approved: false)
        suggested = try #require(repository.proposals.first)
        try screen.use(suggestion: suggested)
        #expect(repository.proposals.isEmpty)
        #expect(screen.suggestions.map(\.id) == [suggested.id])
        #expect(screen.wasUsed(suggested.id))
        await clock.waitForSleepers()
        clock.advance(by: RulesScreenModel.shows)
        for _ in 0..<100 where !screen.suggestions.isEmpty { await Task.yield() }
        #expect(screen.suggestions.isEmpty)
    }

    @Test("taking back a change of the active profile's mode brings the mode back with it")
    func takingBackAProfileModeBringsTheModeBack() throws {
        let profile = try graph.profiles.create(name: "Home", mode: .interactive)
        try graph.profiles.activate(profile.id)
        try graph.history.perform("Change Profile") { try graph.profiles.setMode(.silentAllow, for: profile.id) }
        #expect(repository.mode == .silentAllow)
        graph.history.undo()
        #expect(repository.mode == .interactive)
    }

    private func actions(_ item: RuleSidebarItem, report: @escaping (String) -> Void = { _ in }) -> RuleActions {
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
