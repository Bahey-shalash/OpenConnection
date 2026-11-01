import XCTest
import PolicyCore
@testable import OpenConnectionKit

/// The ID schemes and text markers the app writes into rules, groups, profiles and subscriptions.
@MainActor final class RuleIdentifierSchemesTests: XCTestCase {
    private func assertUpperCaseUUID(_ id: String, _ what: String, line: UInt = #line) {
        XCTAssertNotNil(UUID(uuidString: id), "\(what) is a UUID: \(id)", line: line)
        XCTAssertEqual(id, id.uppercased(), "\(what) is upper case", line: line)
    }

    /// Pins invariants.md D15: groups, profiles and alert rules made by the app carry upper-case `UUID().uuidString` IDs.
    func testGroupsProfilesAndAlertRulesGetUpperCaseUUIDs() async throws {
        let store = makeStore()
        assertUpperCaseUUID(try store.addGroup(name: "Mine").id, "a group ID")
        let profile = try ProfileController(store: store).create(name: "Work")
        assertUpperCaseUUID(profile.id, "a profile ID")
        let source = FakeSource([sampleRequest()])
        let alerts = AlertCoordinator()
        alerts.context.source = source
        alerts.context.authoring = store.repository
        alerts.context.settings = { store.settings.alert }
        await alerts.refresh()
        alerts.queue.choice.lifetime = .forever
        await alerts.submit(.allow)
        assertUpperCaseUUID(try XCTUnwrap(store.rules.first).id, "an alert rule ID")
    }

    /// Pins invariants.md D15: a Control Center verdict rule is `controlcenter:` plus a UUID, found again by that prefix.
    func testControlCenterVerdictRulesCarryThePrefixThatTemporaryVerdictsFindThemBy() throws {
        XCTAssertEqual(TemporaryVerdicts.originPrefix, "controlcenter:")
        let store = makeStore()
        let verdicts = TemporaryVerdicts(store: store)
        let connection = MonitorConnection(id: "c", processPath: "/usr/bin/curl", host: "tracker.example.net", remoteAddress: "203.0.113.4", firstSeen: Date())
        let timed = try verdicts.rule(action: .deny, connections: [connection], level: .host, title: "t", duration: .fiveMinutes)
        XCTAssertTrue(timed.id.hasPrefix("controlcenter:"))
        assertUpperCaseUUID(String(timed.id.dropFirst("controlcenter:".count)), "the part after the prefix")
        let permanent = try verdicts.rule(action: .deny, connections: [connection], level: .host, title: "t", duration: .permanent)
        XCTAssertFalse(permanent.id.hasPrefix("controlcenter:"), "a permanent verdict is an ordinary rule")
        assertUpperCaseUUID(permanent.id, "a permanent verdict's ID")
        XCTAssertTrue(verdicts.allowTemporarily(connection: connection))
        XCTAssertEqual(verdicts.active.count, 1, "only the prefixed, dated rule is a timer")
        XCTAssertTrue(try XCTUnwrap(store.rules.first).id.hasPrefix("controlcenter:"))
    }

    /// Pins invariants.md D15: an alert that timed out marks the rule's notes with the marker text, which the rule query matches.
    func testATimedOutAlertMarksItsRuleWithTheMarkerTheRuleQueryMatches() async throws {
        XCTAssertEqual(RuleRepository.alertTimeoutMarker, "Created automatically after the alert timed out.")
        let store = makeStore()
        store.settings.alert.timeoutEnabled = true
        store.settings.alert.timeoutSeconds = 1
        store.settings.alert.timeoutAction = .allow
        let alerts = AlertCoordinator()
        alerts.context.source = FakeSource([sampleRequest()])
        alerts.context.authoring = store.repository
        alerts.context.settings = { store.settings.alert }
        await alerts.refresh()
        await alerts.tick()
        let rule = try XCTUnwrap(store.rules.first)
        XCTAssertTrue(rule.notes?.contains(RuleRepository.alertTimeoutMarker) == true, rule.notes ?? "no notes")
        XCTAssertEqual(RuleQuery.rules(in: store.repository, item: .suggestion(.alertTimeout)).map(\.id), [rule.id])
    }

    /// Pins invariants.md D15: a subscription and its group are given upper-case UUIDs by the app.
    func testSubscriptionAndItsGroupGetUpperCaseUUIDs() async throws {
        let backend = FakeBackend()
        let store = makeStore()
        await store.attach(backend)
        let info = try await store.mirror.addSubscription(url: "https://lists.example.org/ads.txt", name: "Ads", kind: .blocklist)
        assertUpperCaseUUID(info.descriptor.id, "a subscription ID")
        assertUpperCaseUUID(info.descriptor.groupID, "a subscription's group ID")
    }
}
