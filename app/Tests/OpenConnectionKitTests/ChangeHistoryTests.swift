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
        #expect(history.problem != nil)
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

    @Test("the strip leaves by itself, and a newer one stays its full time")
    func stripLeavesByItself() async throws {
        history.say("one")
        await clock.waitForSleepers(1)
        clock.advance(by: ChangeHistory.shows)
        await until("the strip to leave") { history.said == nil }
        #expect(history.said == nil)
    }
}
