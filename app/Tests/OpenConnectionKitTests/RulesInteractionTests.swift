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
    let clock = ManualClock()
    let scratch = ScratchFolder("rules-interaction")
    let graph: AppGraph
    var screen: RulesScreenModel { graph.rulesScreen }
    var repository: RuleRepository { graph.store.repository }

    init() throws {
        graph = AppGraph.testing(notifier: RecordingNotifier(), clock: clock)
        for id in ["a", "b", "c"] { try graph.store.repository.add(Self.allow(id), approved: true) }
    }
    static func allow(_ id: String) -> Rule {
        var r = Rule(id: id, action: .allow, destination: Destination(.domain, id + ".example.com"))
        r.process = IdentityPattern(path: "/bin/" + id)
        return r
    }
    func rule(_ id: String) throws -> Rule { try #require(repository.rule(id)) }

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
}
