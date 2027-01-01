import AppKit
import Foundation
import PolicyCore
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// Every change the person makes can be taken back and made again, and nothing else is touched by it.
@MainActor struct ChangeHistoryTests {
    private let clock = ManualClock()
    private let graph: AppGraph
    private var repository: RuleRepository { graph.store.repository }
    private var history: ChangeHistory { graph.history }

    init() throws {
        graph = AppGraph.testing(clock: clock)
        for name in ["a", "b", "c"] { try graph.store.repository.add(Rule(id: name, action: .deny, destination: Destination(.host, "\(name).example"))) }
    }
    private func ids() -> [String] { repository.rules.map(\.id) }

    @Test("a deleted rule comes back to its place, with what was known about it, and goes again")
    func deletedRuleComesBackToItsPlace() throws {
        let before = repository.policy.rules
        let known = repository.metadata(for: "b")
        try history.perform("Delete Rule", saying: "Rule deleted") { try repository.delete(ruleIDs: ["b"]) }
        #expect(ids() == ["a", "c"])
        #expect(history.said?.text == "Rule deleted")
        #expect(history.said?.offersUndo == true)
        #expect(history.undoName == "Delete Rule")
        history.undo()
        #expect(repository.policy.rules == before)
        #expect(repository.metadata(for: "b") == known)
        #expect(history.undoName == nil)
        #expect(history.redoName == "Delete Rule")
        history.redo()
        #expect(ids() == ["a", "c"])
    }

    @Test("changes are taken back one after another, the last one first")
    func changesAreTakenBackOneAfterAnother() throws {
        try history.perform("Turn Off Rule") { try repository.setEnabled(false, ruleIDs: ["a"]) }
        try history.perform("Delete Rule") { try repository.delete(ruleIDs: ["c"]) }
        history.undo()
        #expect(ids() == ["a", "b", "c"])
        #expect(repository.rule("a")?.enabled == false)
        history.undo()
        #expect(repository.rule("a")?.enabled == nil)
    }

    @Test("a group comes back with its rules and its name")
    func groupComesBackWithItsRulesAndItsName() throws {
        let group = try repository.addGroup(name: "Work")
        var rule = try #require(repository.rule("a"))
        rule.groupID = group.id
        try repository.update(rule)
        for deleteRules in [true, false] {
            let before = repository.policy
            try history.perform("Delete Group") { try repository.deleteGroup(group.id, deleteRules: deleteRules) }
            #expect(repository.groups.isEmpty)
            history.undo()
            #expect(repository.policy.rules == before.rules)
            #expect(repository.groups == before.groups)
            #expect(repository.groupName(group.id) == "Work")
        }
    }

    @Test("a group that something else has put a rule into meanwhile stays, and the changes before it can still be taken back")
    func groupInUseMeanwhileStays() throws {
        try history.perform("Turn Off Rule") { try repository.setEnabled(false, ruleIDs: ["a"]) }
        let group = try history.perform("New Rule Group") { try repository.addGroup(name: "Work") }
        var rule = try #require(repository.rule("b"))
        rule.groupID = group.id
        try repository.update(rule)
        history.undo()
        #expect(repository.groups.map(\.id) == [group.id])
        #expect(repository.groupName(group.id) == "Work")
        #expect(repository.rule("b")?.groupID == group.id)
        history.undo()
        #expect(repository.rule("a")?.enabled != false)
    }

    @Test("a new group that something else has changed meanwhile keeps its name when it stays")
    func aGroupThatStaysKeepsItsName() throws {
        let group = try history.perform("New Rule Group") { try repository.addGroup(name: "Work") }
        try repository.setGroupEnabled(false, groupID: group.id)
        history.undo()
        #expect(repository.groups.map(\.id) == [group.id])
        #expect(repository.groupMetadata[group.id]?.name == "Work")
    }

    @Test("the name of a list that undo takes away is free again, also when the list was looked at since")
    func aListThatGoesFreesItsName() throws {
        func importAds() throws -> String { try repository.importList(Data("ads.example.com".utf8), fileName: "Ads.txt").groupID }
        let id = try history.perform("Import List File", importAds)
        repository.updateGroupMetadata(id) { $0.lastError = "offline" }
        history.undo()
        #expect(try repository.groups.isEmpty && repository.groupName(importAds()) == "Ads")
    }

    @Test("a profile comes back and is active again when it was")
    func profileComesBackAndIsActiveAgain() throws {
        try repository.addProfile(Profile(id: "p", name: "Travel"))
        repository.activeProfileID = "p"
        try history.perform("Delete Profile") { try repository.deleteProfile("p", deleteRules: false) }
        #expect(repository.activeProfileID == nil)
        history.undo()
        #expect(repository.profiles.map(\.name) == ["Travel"])
        #expect(repository.activeProfileID == "p")
    }

    @Test("taking back a new profile that was turned on since leaves no profile on")
    func takingBackANewProfileTurnsItOff() throws {
        let profiles = ProfileController(store: graph.store)
        let work = try history.perform("New Profile") { try profiles.create(name: "Work") }
        try profiles.activate(work.id)
        history.undo()
        #expect(repository.profiles.isEmpty)
        #expect(repository.activeProfileID == nil)
    }

    @Test("a rule that says it is on is the one that says nothing, and one switched off meanwhile is not", arguments: [true, false])
    func aRuleThatSaysItIsOnIsTheSame(on: Bool) throws {
        try history.perform("Edit Rule") {
            var rule = try #require(repository.rule("a"))
            rule.action = .allow
            try repository.update(rule)
        }
        var stored = try #require(repository.rule("a"))
        stored.enabled = on
        try repository.update(stored)
        history.undo()
        #expect(repository.rule("a")?.action == (on ? .deny : .allow))
    }

    @Test("what others changed in the meantime stays")
    func whatOthersChangedInTheMeantimeStays() throws {
        try history.perform("Delete Rule") { try repository.delete(ruleIDs: ["a"]) }
        try repository.add(Rule(id: "d", action: .allow))
        repository.recordUse(ruleID: "b")
        history.undo()
        #expect(Set(ids()) == ["a", "b", "c", "d"])
        #expect(repository.metadata(for: "b").useCount == 1)
    }

    @Test("a refused change is not remembered, and a new change ends what could be done again")
    func refusedChangeIsNotRemembered() throws {
        #expect(throws: (any Error).self) { try history.perform("Edit Rule") { try repository.update(Rule(id: "missing", action: .deny)) } }
        #expect(history.undoName == nil)
        try history.perform("Delete Rule") { try repository.delete(ruleIDs: ["a"]) }
        history.undo()
        try history.perform("Delete Rule") { try repository.delete(ruleIDs: ["b"]) }
        #expect(history.redoName == nil)
    }

    @Test("while editing is locked a change stays as it is, and the person hears why")
    func whileEditingIsLockedAChangeStays() throws {
        try history.perform("Delete Rule") { try repository.delete(ruleIDs: ["a"]) }
        repository.settings.security.allowRuleEditing = false
        history.undo()
        #expect(ids() == ["b", "c"])
        #expect(history.said?.text == errorText(StoreError.locked))
        #expect(history.said?.offersUndo == false)
        #expect(history.undoName == "Delete Rule")
    }

    @Test("a change inside a change is taken back with it")
    func changeInsideAChange() throws {
        try history.perform("Outer") {
            try repository.delete(ruleIDs: ["a"])
            try history.perform("Inner") { try repository.delete(ruleIDs: ["b"]) }
        }
        history.undo()
        #expect(ids() == ["a", "b", "c"])
        #expect(history.undoName == nil)
    }

    @Test("an older value never replaces one that was changed since")
    func olderValueNeverReplacesANewerOne() throws {
        try history.perform("Turn Off Rules") { try repository.setEnabled(false, ruleIDs: ["a", "b"]) }
        var newer = try #require(repository.rule("a"))
        newer.action = .allow
        try repository.update(newer)
        history.undo()
        #expect(repository.rule("a") == newer)
        #expect(repository.rule("b")?.enabled == nil)
        #expect(history.said?.text == "Undone: Turn Off Rules. What was changed since then stays.")
        try history.perform("Turn Off Rule") { try repository.setEnabled(false, ruleIDs: ["c"]) }
        try repository.delete(ruleIDs: ["c"])
        history.undo()
        #expect(ids() == ["a", "b"], "a rule that was deleted since does not come back")
        #expect(history.said?.text == "This was changed again in the meantime, so it stays as it is now.")
        #expect(history.undoName == nil && history.redoName == nil)
    }

    @Test("what a profile does for new apps comes back only when that was changed")
    func modeComesBackOnlyWhenItWasChanged() throws {
        try repository.addProfile(Profile(id: "p", name: "Work", mode: .silentAllow))
        repository.activeProfileID = "p"
        try history.perform("Rename Profile") {
            var p = try #require(repository.profiles.first)
            p.name = "Office"
            try repository.updateProfile(p)
        }
        repository.mode = .silentDeny
        history.undo()
        #expect(repository.profiles.map(\.name) == ["Work"])
        #expect(repository.mode == .silentDeny)
    }

    @Test("Undo does not switch profiles when that is not allowed any more")
    func undoDoesNotSwitchProfilesWhenNotAllowed() throws {
        try repository.addProfile(Profile(id: "p", name: "Travel"))
        repository.activeProfileID = "p"
        try history.perform("Delete Profile") { try repository.deleteProfile("p", deleteRules: false) }
        repository.settings.security.allowProfileSwitching = false
        history.undo()
        #expect(repository.profiles.map(\.name) == ["Travel"])
        #expect(repository.activeProfileID == nil)
    }

    @Test("after the whole configuration was replaced nothing old can come back")
    func nothingOldComesBackAfterAReplacement() throws {
        let backup = try repository.exportBackup()
        let options = LSBackupExportOptions(exportDate: repository.now, includeCloneExtensions: true, additionalUserIDs: [getuid()])
        let file = try LSBackup.export(repository.configuration, options: options).data
        let restored = try LSBackup.import(file, options: LSBackupImportOptions(now: repository.now))
        let replacements: [() throws -> Void] = [
            { try repository.replace(with: Policy(rules: [Rule(id: "strict", action: .deny)])) }, { try repository.importBackup(backup) },
            { try repository.restoreBackup(restored) }
        ]
        for replace in replacements {
            let id = try #require(ids().first)
            try history.perform("Delete Rule", saying: "Rule deleted") { try repository.delete(ruleIDs: [id]) }
            try replace()
            #expect(history.undoName == nil && history.said == nil)
        }
    }

    @Test("what was done before a change failed can be taken back")
    func whatWasDoneBeforeAFailureCanBeTakenBack() throws {
        #expect(throws: (any Error).self) {
            try history.perform("Block Sites") {
                try repository.delete(ruleIDs: ["a"])
                try repository.update(Rule(id: "missing", action: .deny))
            }
        }
        #expect(ids() == ["b", "c"])
        #expect(history.undoName == "Block Sites")
        history.undo()
        #expect(ids() == ["a", "b", "c"])
    }

    /// Lets the strip look for the pointer `times` times, a second apart.
    private func look(_ times: Int) async {
        for _ in 0..<times {
            await clock.waitForSleepers(1)
            clock.advance(by: ChangeHistory.looks)
            for _ in 0..<50 { await Task.yield() }
        }
    }
    private static let looksAlone = Int(ChangeHistory.shows / ChangeHistory.looks)

    @Test("the strip leaves by itself, and a newer one stays its full time")
    func stripLeavesByItself() async throws {
        history.say("one")
        await look(Self.looksAlone - 1)
        #expect(history.said?.text == "one")
        history.say("two")
        await look(Self.looksAlone - 1)
        #expect(history.said?.text == "two")
        await look(1)
        await until("the strip to leave") { history.said == nil }
        #expect(history.said == nil)
    }

    /// A pointer that already lies where the strip comes up moves nowhere, and macOS reports nothing: the strip left from under the hand.
    @Test("the strip stays while the pointer is on it, moved or not, and its time starts again afterwards")
    func stripStaysUnderThePointer() async throws {
        var isUnderPointer = true
        let here = NSObject()
        let elsewhere = NSObject()
        history.watch(ObjectIdentifier(here)) { isUnderPointer }
        history.watch(ObjectIdentifier(elsewhere)) { false }
        history.say("one")
        await look(Self.looksAlone * 2)
        #expect(history.said?.text == "one")
        isUnderPointer = false
        await look(Self.looksAlone - 1)
        #expect(history.said?.text == "one")
        await look(1)
        await until("the strip to leave") { history.said == nil }
        #expect(history.said == nil)
    }

    @Test("a strip that is gone holds nothing")
    func stripThatIsGoneHoldsNothing() async throws {
        let window = NSObject()
        history.watch(ObjectIdentifier(window)) { true }
        history.watch(ObjectIdentifier(window), isUnderPointer: nil)
        history.say("one")
        await look(Self.looksAlone)
        await until("the strip to leave") { history.said == nil }
        #expect(history.said == nil)
    }

    @Test("what the strip shows is spoken once")
    func stripIsSpokenOnce() throws {
        var spoken: [String] = []
        history.speak = { spoken.append($0) }
        try history.perform("Delete Rule", saying: "Rule deleted") { try repository.delete(ruleIDs: ["b"]) }
        history.undo()
        #expect(spoken == ["Rule deleted", tr("Undone: %@", "Delete Rule")])
    }

    @Test("only a profile with rules leaves something to ask before it is deleted")
    func onlyAProfileWithRulesAsks() throws {
        let work = try ProfileController(store: graph.store).create(name: "Work")
        #expect(!repository.hasRules(inProfile: work.id))
        var rule = Rule(id: "w", action: .deny, destination: Destination(.host, "w.example"))
        rule.profileID = work.id
        try repository.add(rule)
        #expect(repository.hasRules(inProfile: work.id))
    }

    @Test("the menu offers Undo while a text is changed, and not after it was left")
    func menuOffersUndoWhileATextIsChanged() {
        let watch = TypingWatch()
        #expect(!watch.isTyping)
        #expect(watch.title("Undo", "Undo Turn On List") == "Undo Turn On List" && watch.title("Undo", nil) == "Undo")
        NotificationCenter.default.post(name: NSText.didBeginEditingNotification, object: nil)
        #expect(watch.isTyping)
        #expect(watch.title("Undo", "Undo Turn On List") == "Undo", "it acts on the text")
        NotificationCenter.default.post(name: NSText.didEndEditingNotification, object: nil)
        #expect(!watch.isTyping)
    }
}
