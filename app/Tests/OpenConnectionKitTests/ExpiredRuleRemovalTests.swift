import PortsTestSupport
import XCTest
import PolicyCore
@testable import OpenConnectionKit

/// The app removes expired temporary rules: `RuleStore.removeExpiredRules`, which the model's ticker calls every 30 seconds.
@MainActor final class ExpiredRuleRemovalTests: XCTestCase {
    private func timed(_ id: String, deadline: Date) -> Rule {
        var rule = domainRule(.allow, "\(id).example.com", id: id)
        rule.lifetime = Lifetime(.untilDate, deadline: deadline)
        return rule
    }

    /// Pins invariants.md F28: only rules whose date has passed are deleted, and they are kept to be made permanent.
    func testOnlyRulesPastTheirDateAreDeletedAndKeptInMemory() throws {
        let clock = ManualClock()
        let store = makeStore(clock)
        try store.add(timed("soon", deadline: clock.now().addingTimeInterval(10)))
        try store.add(timed("later", deadline: clock.now().addingTimeInterval(1_000)))
        try store.add(domainRule(.allow, "forever.example.com", id: "forever"))
        XCTAssertEqual(try store.removeExpiredRules(), 0)
        clock.advance(by: 10)
        // Row 19, `Lifetime.hasExpired(at:)`: a rule is live until its deadline is earlier than now, so one tick at the deadline keeps it.
        XCTAssertEqual(try store.removeExpiredRules(), 0, "a deadline equal to now has not passed, as in the engine")
        clock.advance(by: 1)
        XCTAssertEqual(try store.removeExpiredRules(), 1)
        XCTAssertEqual(store.rules.map(\.id), ["later", "forever"])
        XCTAssertEqual(store.expiredTemporary.map(\.id), ["soon"])
        XCTAssertNil(store.repository.ruleMetadata["soon"], "the metadata goes with the rule")
    }

    /// Pins invariants.md F28: the last 200 expired rules are kept and none of them is saved to disk.
    func testTheLastTwoHundredExpiredRulesAreKeptAndNotSaved() throws {
        let clock = ManualClock()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("oc-expired-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let persistence = JSONFilePersistence(url: dir.appendingPathComponent("configuration.json"))
        let store = makeStore(clock, persistence: persistence)
        for i in 0..<205 { try store.add(timed(String(format: "r%03d", i), deadline: clock.now().addingTimeInterval(5))) }
        clock.advance(by: 6)
        XCTAssertEqual(try store.removeExpiredRules(), 205)
        XCTAssertEqual(store.expiredTemporary.count, 200)
        XCTAssertEqual(store.expiredTemporary.first?.id, "r005")
        XCTAssertEqual(store.expiredTemporary.last?.id, "r204")
        XCTAssertTrue(makeStore(clock, persistence: persistence).expiredTemporary.isEmpty, "not saved across launches")
    }

    /// Pins invariants.md F28: with editing locked the delete is refused; the expired rules stay stored and never match.
    func testWithEditingLockedExpiredRulesStayStoredAndNeverMatch() throws {
        let clock = ManualClock()
        let store = makeStore(clock)
        let rule = timed("old", deadline: clock.now().addingTimeInterval(5))
        try store.add(rule)
        XCTAssertTrue(store.isActive(rule))
        store.settings.security.allowRuleEditing = false
        clock.advance(by: 60)
        XCTAssertThrowsError(try store.removeExpiredRules()) { XCTAssertEqual($0 as? StoreError, .locked) }
        XCTAssertEqual(store.rules.map(\.id), ["old"])
        XCTAssertTrue(store.expiredTemporary.isEmpty)
        XCTAssertFalse(store.isActive(rule), "an expired rule is inactive whether or not it was deleted")
    }

    /// Pins invariants.md F28: nothing but the ticker's call removes an expired rule, so without it the rule stays.
    func testWithoutTheTickerAnExpiredRuleStaysStored() throws {
        let clock = ManualClock()
        let store = makeStore(clock)
        try store.add(timed("old", deadline: clock.now().addingTimeInterval(5)))
        clock.advance(by: 3_600)
        XCTAssertEqual(store.rules.map(\.id), ["old"])
        XCTAssertEqual(AppGraph.testing(notifier: RecordingNotifier()).lifecycle.backgroundTasksRunning, false, "the ticker starts only with start()")
    }
}
