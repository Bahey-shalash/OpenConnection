import Foundation
import PolicyCore
import PortsTestSupport
import SharedTestSupport
import Testing
@testable import OpenConnectionKit

/// The app removes expired temporary rules: `RuleStore.removeExpiredRules`, which the model's ticker calls every 30 seconds.
///
/// Placeholder: `RuleStoreTests` is still an XCTest class, so these tests cannot be an extension of it yet. Whoever converts it moves
/// this suite into `RuleStoreTests+ExpiredRules.swift` and deletes this file.
@MainActor struct RuleStoreExpiredRulesTests {
    private let scratch = ScratchFolder("expired-rules")

    private func timed(_ id: String, deadline: Date) -> Rule {
        var rule = domainRule(.allow, "\(id).example.com", id: id)
        rule.lifetime = Lifetime(.untilDate, deadline: deadline)
        return rule
    }

    /// Pins invariants.md F28: only rules whose date has passed are deleted, and they are kept to be made permanent.
    @Test("only rules past their date are deleted and they are kept in memory")
    func onlyRulesPastTheirDateAreDeletedAndKeptInMemory() throws {
        let clock = ManualClock()
        let store = makeStore(clock)
        try store.add(timed("soon", deadline: clock.now().addingTimeInterval(10)))
        try store.add(timed("later", deadline: clock.now().addingTimeInterval(1_000)))
        try store.add(domainRule(.allow, "forever.example.com", id: "forever"))
        #expect(try store.removeExpiredRules() == 0)
        clock.advance(by: 10)
        // Row 19, `Lifetime.hasExpired(at:)`: a rule is live until its deadline is earlier than now, so one tick at the deadline keeps it.
        #expect(try store.removeExpiredRules() == 0, "a deadline equal to now has not passed, as in the engine")
        clock.advance(by: 1)
        #expect(try store.removeExpiredRules() == 1)
        #expect(store.rules.map(\.id) == ["later", "forever"])
        #expect(store.expiredTemporary.map(\.id) == ["soon"])
        #expect(store.repository.ruleMetadata["soon"] == nil, "the metadata goes with the rule")
    }

    /// Pins invariants.md F28: the last 200 expired rules are kept and none of them is saved to disk.
    @Test("the last two hundred expired rules are kept and not saved")
    func lastTwoHundredExpiredRulesAreKeptAndNotSaved() throws {
        let clock = ManualClock()
        let dir = try scratch.directory()
        let persistence = JSONFilePersistence(url: dir.appendingPathComponent("configuration.json"))
        let store = makeStore(clock, persistence: persistence)
        for i in 0..<205 { try store.add(timed(String(format: "r%03d", i), deadline: clock.now().addingTimeInterval(5))) }
        clock.advance(by: 6)
        #expect(try store.removeExpiredRules() == 205)
        #expect(store.expiredTemporary.count == 200)
        #expect(store.expiredTemporary.first?.id == "r005")
        #expect(store.expiredTemporary.last?.id == "r204")
        #expect(makeStore(clock, persistence: persistence).expiredTemporary.isEmpty, "not saved across launches")
    }

    /// Pins invariants.md F28: with editing locked the delete is refused; the expired rules stay stored and never match.
    @Test("with editing locked expired rules stay stored and never match")
    func withEditingLockedExpiredRulesStayStoredAndNeverMatch() throws {
        let clock = ManualClock()
        let store = makeStore(clock)
        let rule = timed("old", deadline: clock.now().addingTimeInterval(5))
        try store.add(rule)
        #expect(store.isActive(rule))
        store.settings.security.allowRuleEditing = false
        clock.advance(by: 60)
        #expect(throws: StoreError.locked) { try store.removeExpiredRules() }
        #expect(store.rules.map(\.id) == ["old"])
        #expect(store.expiredTemporary.isEmpty)
        #expect(!store.isActive(rule), "an expired rule is inactive whether or not it was deleted")
    }

    /// Pins invariants.md F28: nothing but the ticker's call removes an expired rule, so without it the rule stays.
    @Test("without the ticker an expired rule stays stored")
    func withoutTheTickerAnExpiredRuleStaysStored() throws {
        let clock = ManualClock()
        let store = makeStore(clock)
        try store.add(timed("old", deadline: clock.now().addingTimeInterval(5)))
        clock.advance(by: 3_600)
        #expect(store.rules.map(\.id) == ["old"])
        #expect(!AppGraph.testing(notifier: RecordingNotifier()).lifecycle.backgroundTasksRunning, "the ticker starts only with start()")
    }
}
