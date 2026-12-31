@testable import OpenConnectionKit
import Foundation
import Testing

extension ConfigurationMirrorTests {
    /// Pins invariants.md U23: an online list is added with the manual schedule unless Weekly or Monthly is chosen.
    @Test("an online list is added with the manual schedule unless weekly or monthly is chosen")
    func onlineListIsAddedWithTheManualScheduleByDefault() async throws {
        #expect(SubscriptionInterval.manual.rawValue == 0)
        let backend = FakeBackend()
        let store = makeStore()
        await store.attach(backend)
        let info = try await store.mirror.addSubscription(url: "https://lists.example.org/ads.txt", name: "Ads", kind: .blocklist)
        #expect(info.descriptor.updateIntervalSeconds == 0, "downloaded when added, then only on Update Now")
        let weekly = try await store.mirror.addSubscription(url: "https://lists.example.org/more.txt", name: "More", kind: .blocklist, interval: .weekly)
        #expect(weekly.descriptor.updateIntervalSeconds == 604_800)
    }

    @Test("an online list is added, updated, rescheduled, switched off and removed through the service")
    func onlineListIsAddedUpdatedRescheduledSwitchedOffAndRemovedThroughTheService() async throws {
        let backend = FakeBackend()
        await backend.setPush(true)
        let store = makeStore()
        await store.attach(backend)
        let info = try await store.mirror.addSubscription(
            url: "https://lists.example.org/ads.txt", name: "Ads", kind: .blocklist, interval: .weekly, disableNewAllowRules: false)
        #expect(info.descriptor.updateIntervalSeconds == 604_800)
        #expect(store.mirror.status.subscriptions.count == 1)
        #expect(store.groupName(info.descriptor.groupID) == "Ads")
        #expect(store.blocklists.map(\.id) == [info.descriptor.groupID])
        #expect(store.mirror.subscription(forGroup: info.descriptor.groupID)?.descriptor.id == info.descriptor.id)
        let result = try await store.mirror.updateSubscription(info, force: true)
        #expect(SubscriptionText.outcome(result) == "Updated. 1 rules applied.")
        #expect(store.rules(inGroup: info.descriptor.groupID).count == 1)
        #expect(SubscriptionText.parseCounts(result.info) == ["Cosmetic rules ignored: 12", "Unsupported rules: 3"])
        #expect(SubscriptionText.phase(result.info) == "Up to date")
        try await store.mirror.setSubscriptionSchedule(store.mirror.status.subscriptions[0], .monthly)
        #expect(store.mirror.status.subscriptions[0].descriptor.updateIntervalSeconds == 2_592_000)
        try await store.mirror.setSubscriptionActive(store.mirror.status.subscriptions[0], active: false)
        #expect(store.mirror.status.subscriptions[0].phase == .disabled)
        try await store.mirror.removeSubscription(store.mirror.status.subscriptions[0], deleteRules: true)
        #expect(store.mirror.status.subscriptions.isEmpty)
        #expect(store.rules.isEmpty)
        #expect(store.blocklists.isEmpty)
        let calls = await backend.subscriptionCalls
        #expect(calls.last?.hasPrefix("remove:") == true)
        #expect(calls.last?.hasSuffix(":true") == true)
    }

    @Test("a row that is leaving still says what it said, and a failure is not told twice")
    func leavingRowKeepsItsWords() {
        let memory = RowMemory()
        #expect(memory.text("name", isThere: false) { "Unnamed List" } == "Unnamed List")
        #expect(memory.text("name", isThere: true) { "Ads" } == "Ads")
        #expect(memory.text("name", isThere: false) { "Unnamed List" } == "Ads")
        let failure = CommandOutcome(text: "Update failed: no answer.", failed: true)
        #expect(failure.repeats("no answer") && !failure.repeats("another reason") && !failure.repeats(nil))
        #expect(!CommandOutcome(text: "no answer", failed: false).repeats("no answer"))
    }

    @Test(
        "an address that is not a plain HTTPS list address is refused before anything is sent",
        arguments: ["http://example.org/x", "https://u:p@example.org/x", "not a url", "https://example.org/x#f"])
    func addressThatIsNotAPlainHTTPSListAddressIsRefusedBeforeAnythingIsSent(bad: String) async throws {
        let backend = FakeBackend()
        await backend.setPush(true)
        let store = makeStore()
        await store.attach(backend)
        await #expect(throws: (any Error).self, "accepted \(bad)") {
            _ = try await store.mirror.addSubscription(url: bad, name: "Bad", kind: .blocklist)
        }
        let calls = await backend.subscriptionCalls
        #expect(calls.isEmpty)
    }

    @Test("an empty or repeated name, local mode and a locked store are refused")
    func emptyOrRepeatedNameLocalModeAndALockedStoreAreRefused() async throws {
        let backend = FakeBackend()
        await backend.setPush(true)
        let store = makeStore()
        await store.attach(backend)
        await #expect(throws: (any Error).self, "empty name") {
            _ = try await store.mirror.addSubscription(url: "https://example.org/x", name: "  ", kind: .ruleGroup)
        }
        let calls = await backend.subscriptionCalls
        #expect(calls.isEmpty)
        _ = try await store.mirror.addSubscription(url: "https://example.org/x", name: "One", kind: .ruleGroup)
        await #expect(throws: (any Error).self, "duplicate name") {
            _ = try await store.mirror.addSubscription(url: "https://example.org/y", name: "one", kind: .ruleGroup)
        }
        let local = makeStore()
        let localError = await #expect(throws: (any Error).self, "local mode") {
            _ = try await local.mirror.addSubscription(url: "https://example.org/x", name: "L", kind: .blocklist)
        }
        #expect(String(describing: try #require(localError)).contains("background service"))
        store.settings.security.allowRuleEditing = false
        await #expect(throws: StoreError.locked, "locked") {
            _ = try await store.mirror.addSubscription(url: "https://example.org/z", name: "Locked", kind: .blocklist)
        }
    }
}
