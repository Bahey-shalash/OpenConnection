import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// Two rules for one choice: lists show one, and what happens to it happens to both.
@MainActor struct RulePairsTests {
    private let store = makeStore(ManualClock())
    private var repository: RuleRepository { store.repository }
    private let signed = IdentityPattern(codeIdentifier: "com.example.app", teamIdentifier: "TEAM123456", requireTrustedSignature: true)

    /// Returns the id of the first.
    private func block(id: String = "block", lifetime: Lifetime? = nil) throws -> String {
        var rule = Rule(id: id, action: .deny, priority: RulePriority.extraHigh)
        (rule.process, rule.lifetime) = (IdentityPattern(path: "/opt/app"), lifetime)
        var second = rule
        (second.id, second.process) = (RulePair.partner(of: rule.id), signed)
        try repository.add([rule, second], approved: false)
        return rule.id
    }

    @Test("lists show one rule, and a connection that the other decided leads to it")
    func listsShowOne() throws {
        let id = try block()
        for item in [RuleSidebarItem.all, .denied, .unapproved] { #expect(RuleQuery.rules(in: repository, item: item).map(\.id) == [id]) }
        #expect(repository.rules.isSecond(RulePair.partner(of: id)) && !repository.rules.isSecond(id))
        #expect(repository.rules.shownCount == 1)
        var alone = Rule(id: "other" + RulePair.suffix, action: .deny)
        alone.process = signed
        try repository.add(alone, approved: true)
        #expect(!repository.rules.isSecond(alone.id), "a rule is never hidden without the one that stands for it")
    }

    @Test("a block of one place counts as one on the Apps page")
    func aBlockedPlaceCountsOnce() throws {
        var rule = try #require(repository.rule(try block()))
        rule.destination = Destination(.host, "a.example")
        try repository.update(rule)
        let app = AppSubject(path: "/opt/app", codeIdentifier: "com.example.app", teamIdentifier: "TEAM123456")
        let standing = AppStanding.evaluate([app], configuration: repository.configuration, profileID: nil, allowApplePrograms: false, at: repository.now)
        #expect(repository.rules.count == 2 && standing[app.path]?.exceptions == 1)
    }

    @Test("switching off, approving and deleting either one does it to both", arguments: [true, false])
    func bothAreSwitchedAndDeleted(byFirst: Bool) throws {
        let first = try block()
        let id = byFirst ? first : RulePair.partner(of: first)
        try repository.setEnabled(false, ruleIDs: [id])
        #expect(repository.rules.allSatisfy { $0.enabled == false })
        repository.approve(ruleIDs: [id])
        #expect(repository.rules.allSatisfy { repository.metadata(for: $0.id).approved })
        try repository.delete(ruleIDs: [id])
        #expect(repository.rules.isEmpty)
    }

    @Test("a backup brings both back as one")
    func aBackupKeepsThePair() throws {
        let id = try block()
        let rules = Array(repository.rules)
        let other = makeStore(ManualClock()).repository
        try other.importBackup(try repository.exportBackup(), chosenFile: true, hasAccount: { _ in true })
        #expect(other.rules.map(\.id) == rules.map(\.id) && other.rules.map(\.process) == rules.map(\.process))
        #expect(other.rules.firsts.map(\.id) == [id])
    }

    @Test("moving a rule to a profile moves both, and counts one")
    func aProfileTakesBoth() throws {
        let id = try block()
        try repository.addProfile(Profile(id: "work", name: "Work", mode: .interactive))
        #expect(try ProfileController(store: store).move(rules: [id], to: "work") == 1)
        #expect(repository.rules.allSatisfy { $0.profileID == "work" } && repository.rules.shownCount == 1)
    }

    @Test("an edit holds for both, and one that names another app ends the second")
    func anEditHoldsForBoth() throws {
        var rule = try #require(repository.rule(try block()))
        (rule.destination, rule.profileID) = (Destination(.host, "a.example"), nil)
        try repository.update(rule)
        let second = try #require(repository.rule(RulePair.partner(of: rule.id)))
        #expect(second.action == .deny && second.destination == rule.destination && second.process == signed)
        rule.process = IdentityPattern(path: "/opt/other")
        try repository.update(rule)
        #expect(repository.rules.map(\.id) == [rule.id])
    }

    @Test("a block that is turned around names the app by its signature, as any other allow does", arguments: [Action.allow, .ask])
    func aBlockTurnedAround(action: Action) throws {
        var rule = try #require(repository.rule(try block()))
        rule.action = action
        try repository.update(rule)
        #expect(repository.rules.map(\.id) == [rule.id] && repository.rules.first?.process == signed && repository.rules.first?.action == action)
        let id = try block(id: "other")
        var renamed = try #require(repository.rule(id))
        (renamed.action, renamed.process) = (action, IdentityPattern(path: "/opt/other"))
        try repository.update(renamed)
        #expect(repository.rule(id) == renamed, "it was given another app at the same time")
    }

    @Test("a rule that only has the ID of a second is left alone")
    func aStrangerWithTheIDIsLeftAlone() throws {
        var rule = Rule(id: "mine", action: .allow)
        rule.process = IdentityPattern(path: "/opt/app")
        let other = Rule(id: RulePair.partner(of: rule.id), action: .allow)
        try repository.add([rule, other], approved: false)
        #expect(Set(RuleQuery.rules(in: repository, item: .all).map(\.id)) == [rule.id, other.id])
        repository.approve(ruleIDs: [rule.id])
        #expect(!repository.metadata(for: other.id).approved)
        try repository.setEnabled(false, ruleIDs: [rule.id])
        rule.notes = "changed"
        try repository.update(rule)
        rule.process = IdentityPattern(path: "/opt/other")
        try repository.update(rule)
        try repository.delete(ruleIDs: [rule.id])
        #expect(Array(repository.rules) == [other])
    }

    @Test(
        "a pair from a file stays one, whatever lives here under its IDs, and counts once",
        arguments: ["retainExisting", "preferImported", "replaceGroup"], [nil, 0, 1] as [Int?])
    func anImportKeepsThePair(named: String, taken: Int?) throws {
        let strategy = try #require(RuleImportStrategy(rawValue: named))
        _ = try block()
        let file = Array(repository.rules)
        let other = makeStore(ManualClock()).repository
        let group = try other.addGroup(name: "G").id
        if let taken {
            var elsewhere = Rule(id: file[taken].id, action: .allow)
            elsewhere.process = IdentityPattern(path: "/opt/elsewhere")
            try other.add(elsewhere, approved: true)
        }
        for round in 1...2 {
            let result = try other.importRules(file, intoGroup: group, strategy: strategy)
            let rules = other.rules(inGroup: group)
            #expect(rules.count == 2 && rules.shownCount == 1)
            #expect(result.count == (round == 1 || strategy == .replaceGroup ? 1 : 0))
        }
        #expect(other.rules.count == (taken == nil ? 2 : 3))
    }

    @Test("the rule that is shown has the use of both, so a block that works is not among those never used")
    func theUseOfBothIsShown() throws {
        let id = try block()
        repository.applyUsage([RuleUsageEntry(ruleID: RulePair.partner(of: id), lastMatch: 2_000, matchCount: 3)])
        #expect(repository.metadata(for: id).useCount == 3)
        repository.applyUsage([
            RuleUsageEntry(ruleID: id, lastMatch: 1_000, matchCount: 2), RuleUsageEntry(ruleID: RulePair.partner(of: id), lastMatch: 2_000, matchCount: 3)
        ])
        #expect(repository.metadata(for: id).useCount == 5 && repository.metadata(for: id).lastUsedAt == Date(timeIntervalSince1970: 2_000))
        #expect(repository.metadata(for: RulePair.partner(of: id)).useCount == 0)
    }

    @Test("a pair that ran out is made permanent as a pair")
    func anEndedPairComesBackAsOne() throws {
        let id = try block(lifetime: Lifetime(.untilDate, deadline: repository.now.addingTimeInterval(-1)))
        #expect(try repository.removeExpiredRules() == 2)
        #expect(RuleQuery.rules(in: repository, item: .suggestion(.expiredTemporary)).map(\.id) == [id])
        let back = try repository.makeExpiredPermanent(id)
        #expect(repository.rules.firsts.map(\.id) == [back.id] && repository.rules.count == 2)
        #expect(repository.rules.contains { $0.process == IdentityPattern(path: "/opt/app") } && repository.rules.contains { $0.process == signed })
        #expect(repository.expiredTemporary.isEmpty)
    }
}
