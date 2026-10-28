import XCTest
import PolicyCore
@testable import OpenConnectionKit

/// Rule notifications and sounds fire once per connection, and keep firing on a machine that stays up.
@MainActor final class RuleActionDispatcherTests: XCTestCase {
    private func rig() throws -> (RuleActionDispatcher, RecordingNotifier) {
        let store = makeStore()
        var rule = domainRule(.deny, "ads.example.net", id: "r1")
        rule.notify = true
        try store.add(rule)
        let notifier = RecordingNotifier()
        return (RuleActionDispatcher(store: store, notifier: notifier), notifier)
    }

    func testAConnectionNotifiesOnce() throws {
        let (dispatcher, notifier) = try rig()
        for _ in 0..<3 { dispatcher.connectionSeen(id: "c1", ruleID: "r1", process: "curl", host: "ads.example.net", outcome: "denied") }
        XCTAssertEqual(notifier.posted.count, 1)
    }

    /// BUG-MDL-07: once the remembered IDs reach the cap the oldest half is forgotten, so later connections still notify.
    func testNotificationsContinueAfterTheRememberedIDsFillUp() throws {
        let (dispatcher, notifier) = try rig()
        dispatcher.maximumSeen = 10
        for n in 0..<35 { dispatcher.connectionSeen(id: "c\(n)", ruleID: "r1", process: "curl", host: "ads.example.net", outcome: "denied") }
        XCTAssertEqual(notifier.posted.count, 35, "every distinct connection notified, also after the cap")
        dispatcher.connectionSeen(id: "c34", ruleID: "r1", process: "curl", host: "ads.example.net", outcome: "denied")
        XCTAssertEqual(notifier.posted.count, 35, "a recent connection is still remembered")
    }
}
