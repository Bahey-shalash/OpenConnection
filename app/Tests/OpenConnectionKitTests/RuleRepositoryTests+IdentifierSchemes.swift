import Foundation
import PolicyCore
import Testing

@testable import OpenConnectionKit

/// The ID schemes and text markers the app writes into rules, groups, profiles and subscriptions.
extension RuleRepositoryTests {
    /// Pins invariants.md D15: groups, profiles and alert rules made by the app carry upper-case `UUID().uuidString` IDs.
    @Test("groups, profiles and alert rules get upper-case UUIDs")
    func groupsProfilesAndAlertRulesGetUpperCaseUUIDs() async throws {
        let store = makeStore()
        expectUpperCaseUUID(try store.addGroup(name: "Mine").id, "a group ID")
        let profile = try ProfileController(store: store).create(name: "Work")
        expectUpperCaseUUID(profile.id, "a profile ID")
        let source = FakeSource([sampleRequest()])
        let alerts = AlertCoordinator()
        alerts.context.source = source
        alerts.context.authoring = store.repository
        alerts.context.settings = { store.settings.alert }
        await alerts.refresh()
        alerts.queue.choice.lifetime = .forever
        await alerts.submit(.allow)
        expectUpperCaseUUID(try #require(store.rules.first).id, "an alert rule ID")
    }

    /// Pins invariants.md D15: an alert that timed out marks the rule's notes with the marker text, which the rule query matches.
    @Test("a timed-out alert marks its rule with the marker the rule query matches")
    func timedOutAlertMarksItsRuleWithTheMarkerTheRuleQueryMatches() async throws {
        #expect(RuleRepository.alertTimeoutMarker == "Created automatically after the alert timed out.")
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
        let rule = try #require(store.rules.first)
        #expect(rule.notes?.contains(RuleRepository.alertTimeoutMarker) == true, "\(rule.notes ?? "no notes")")
        #expect(RuleQuery.rules(in: store.repository, item: .suggestion(.alertTimeout)).map(\.id) == [rule.id])
    }

    /// Pins invariants.md D15: a subscription and its group are given upper-case UUIDs by the app.
    @Test("a subscription and its group get upper-case UUIDs")
    func subscriptionAndItsGroupGetUpperCaseUUIDs() async throws {
        let backend = FakeBackend()
        let store = makeStore()
        await store.attach(backend)
        let info = try await store.mirror.addSubscription(url: "https://lists.example.org/ads.txt", name: "Ads", kind: .blocklist)
        expectUpperCaseUUID(info.descriptor.id, "a subscription ID")
        expectUpperCaseUUID(info.descriptor.groupID, "a subscription's group ID")
    }
}
