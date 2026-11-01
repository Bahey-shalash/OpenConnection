import XCTest
import PolicyCore
import PolicyService
import AgentClient
import TrafficStats
@testable import OpenConnectionKit
import PolicyWire

// MARK: service-backed status, profile, push, subscriptions

@MainActor final class ServiceFeatureTests: XCTestCase {
    func attached(_ backend: FakeBackend, push: Bool = true) async -> RuleStore {
        await backend.setPush(push)
        let store = makeStore()
        await store.attach(backend)
        return store
    }
    func testAttachReadsStatusAndSubscribesToPush() async throws {
        let backend = FakeBackend()
        await backend.setNetwork(
            NetworkStatus(
                snapshot: try FakeBackend.decode([
                    "satisfied": true, "interfaceKind": "wifi", "ssid": "HomeNet", "gateway": "192.0.2.1", "observedAt": "2027-01-15T08:00:00Z"
                ]), matchedProfileID: nil, outcome: .noMatch))
        await backend.setVerification(try FakeBackend.decode(["enabled": true, "reportsChecked": 40, "mismatchCount": 2, "recent": []]))
        let store = await attached(backend)
        XCTAssertTrue(store.mirror.pushActive)
        let calls = await backend.subscribeCalls
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(store.mirror.status.networkStatus?.snapshot?.ssid, "HomeNet")
        XCTAssertEqual(store.mirror.status.networkStatus?.outcome, .noMatch)
        XCTAssertEqual(store.mirror.status.filterVerification?.mismatchCount, 2)
        XCTAssertEqual(store.mirror.status.trafficStatus?.state, .ok)
        let without = await attached(FakeBackend(), push: false)
        XCTAssertFalse(without.mirror.pushActive, "an unavailable push falls back to polling")
    }
    func testPushedHintsRefreshOnlyWhatChanged() async throws {
        let backend = FakeBackend()
        let store = await attached(backend)
        await backend.setRule(domainRule(.deny, "pushed.example.com", id: "pushed"))
        await store.mirror.handleChange(
            try WireCoding.decoder.decode(ChangeNotification.self, from: Data("{\"sequence\":1,\"kinds\":[\"configuration\"]}".utf8)))
        XCTAssertEqual(store.rules.map(\.id), ["pushed"])
        await backend.setVerification(try FakeBackend.decode(["enabled": true, "reportsChecked": 5, "mismatchCount": 1, "recent": []]))
        await store.mirror.handleChange(
            try WireCoding.decoder.decode(ChangeNotification.self, from: Data("{\"sequence\":2,\"kinds\":[\"filterVerification\"]}".utf8)))
        XCTAssertEqual(store.mirror.status.filterVerification?.mismatchCount, 1)
        var prompts = 0
        store.onPromptsChanged = { prompts += 1 }
        await store.mirror.handleChange(try WireCoding.decoder.decode(ChangeNotification.self, from: Data("{\"sequence\":3,\"kinds\":[\"prompts\"]}".utf8)))
        XCTAssertEqual(prompts, 1)
        // A missing sequence number means a hint was lost, so everything is re-read.
        await backend.setRule(domainRule(.deny, "second.example.com", id: "second"))
        await store.mirror.handleChange(try WireCoding.decoder.decode(ChangeNotification.self, from: Data("{\"sequence\":9,\"kinds\":[\"network\"]}".utf8)))
        XCTAssertEqual(Set(store.rules.map(\.id)), ["pushed", "second"])
    }
    func testPushViaTheHandlerAndPollingAsASafetyNet() async throws {
        let backend = FakeBackend()
        let store = await attached(backend)
        await backend.setRule(domainRule(.deny, "late.example.com", id: "late"))
        for _ in 0..<5 { await store.poll() }
        XCTAssertTrue(store.rules.isEmpty, "with push active, five polls in a row do nothing")
        await store.poll()
        XCTAssertEqual(store.rules.map(\.id), ["late"], "the sixth poll reads the service")
        let poller = await attached(FakeBackend(), push: false)
        XCTAssertFalse(poller.mirror.pushActive)
    }
    func testActiveProfileGoesThroughSetActiveProfileAndRefusalsRevert() async throws {
        let backend = FakeBackend()
        let store = await attached(backend)
        let c = ProfileController(store: store)
        let p = try c.create(name: "Café", mode: .silentDeny)
        await store.flushRemote()
        var seen: [String?] = []
        store.onActiveProfileChange = { seen.append($0) }
        try c.activate(p.id)
        await store.flushRemote()
        let sets = await backend.profileSets
        XCTAssertEqual(sets, [p.id])
        XCTAssertEqual(store.mirror.status.activeProfileState?.source, .manual)
        XCTAssertEqual(store.mode, .silentDeny)
        XCTAssertEqual(seen, [p.id])
        await backend.setRefuse(.unauthorized)
        try c.activate(nil)
        await store.flushRemote()
        XCTAssertEqual(store.activeProfileID, p.id, "the service refused, so the old profile stays")
        XCTAssertTrue(store.syncMessage?.contains("refused") == true, store.syncMessage ?? "")
        XCTAssertEqual(seen.last, p.id)
    }
    func testActiveProfileChangeFromAPushUpdatesTheStoreAndNotifiesTheDNSSide() async throws {
        let backend = FakeBackend()
        let store = await attached(backend)
        _ = try ProfileController(store: store).create(name: "Work")
        await store.flushRemote()
        let id = try XCTUnwrap(store.profiles.first?.id)
        var seen: [String?] = []
        store.onActiveProfileChange = { seen.append($0) }
        await backend.setActiveProfileFromOutside(id)
        await store.mirror.handleChange(
            try WireCoding.decoder.decode(ChangeNotification.self, from: Data("{\"sequence\":1,\"kinds\":[\"activeProfile\"]}".utf8)))
        XCTAssertEqual(store.activeProfileID, id)
        XCTAssertEqual(seen, [id])
        let sets = await backend.profileSets
        XCTAssertTrue(sets.isEmpty, "a pushed change is not sent back")
    }
    func testActivationModelForwardsProfileChangesOnlyAfterTheControllerExists() async {
        let stub = StubSystemExtensionActivator()
        var built = 0
        let m = ActivationModel(
            activator: stub,
            factory: {
                built += 1
                return stub
            })
        m.activeProfileDidChange("a")
        XCTAssertTrue(stub.profileChanges.isEmpty)
        XCTAssertEqual(built, 0, "a profile switch never builds the controller")
        await m.activate(.dnsProxy)
        m.activeProfileDidChange("b")
        XCTAssertEqual(stub.profileChanges, ["b"])
        let model = AppGraph.testing(activator: stub)
        model.store.activeProfileID = nil
        let p = Profile(id: "p1", name: "P")
        try? model.store.addProfile(p)
        model.store.activeProfileID = "p1"
        model.store.activeProfileID = nil
        XCTAssertEqual(stub.profileChanges.suffix(2), ["p1", nil])
    }
    func testSubscriptionsAddUpdateRemoveThroughTheService() async throws {
        let backend = FakeBackend()
        let store = await attached(backend)
        let info = try await store.mirror.addSubscription(
            url: "https://lists.example.org/ads.txt", name: "Ads", kind: .blocklist, interval: .weekly, disableNewAllowRules: false)
        XCTAssertEqual(info.descriptor.updateIntervalSeconds, 604_800)
        XCTAssertEqual(store.mirror.status.subscriptions.count, 1)
        XCTAssertEqual(store.groupName(info.descriptor.groupID), "Ads")
        XCTAssertEqual(store.blocklists.map(\.id), [info.descriptor.groupID])
        XCTAssertEqual(store.mirror.subscription(forGroup: info.descriptor.groupID)?.descriptor.id, info.descriptor.id)
        let result = try await store.mirror.updateSubscription(info, force: true)
        XCTAssertEqual(SubscriptionText.outcome(result), "Updated. 1 rules applied.")
        XCTAssertEqual(store.rules(inGroup: info.descriptor.groupID).count, 1)
        XCTAssertEqual(SubscriptionText.parseCounts(result.info), ["Cosmetic rules ignored: 12", "Unsupported rules: 3"])
        XCTAssertEqual(SubscriptionText.phase(result.info), "Up to date")
        try await store.mirror.setSubscriptionSchedule(store.mirror.status.subscriptions[0], .monthly)
        XCTAssertEqual(store.mirror.status.subscriptions[0].descriptor.updateIntervalSeconds, 2_592_000)
        try await store.mirror.setSubscriptionActive(store.mirror.status.subscriptions[0], active: false)
        XCTAssertEqual(store.mirror.status.subscriptions[0].phase, .disabled)
        try await store.mirror.removeSubscription(store.mirror.status.subscriptions[0], deleteRules: true)
        XCTAssertTrue(store.mirror.status.subscriptions.isEmpty)
        XCTAssertTrue(store.rules.isEmpty)
        XCTAssertTrue(store.blocklists.isEmpty)
        let calls = await backend.subscriptionCalls
        XCTAssertEqual(calls.last?.hasPrefix("remove:"), true)
        XCTAssertTrue(calls.last?.hasSuffix(":true") == true)
    }
    func testSubscriptionInputIsCheckedBeforeAnythingIsSent() async throws {
        let backend = FakeBackend()
        let store = await attached(backend)
        for bad in ["http://example.org/x", "https://u:p@example.org/x", "not a url", "https://example.org/x#f"] {
            do {
                _ = try await store.mirror.addSubscription(url: bad, name: "Bad", kind: .blocklist)
                XCTFail("accepted \(bad)")
            } catch {}
        }
        do {
            _ = try await store.mirror.addSubscription(url: "https://example.org/x", name: "  ", kind: .ruleGroup)
            XCTFail("empty name")
        } catch {}
        let calls = await backend.subscriptionCalls
        XCTAssertTrue(calls.isEmpty)
        _ = try await store.mirror.addSubscription(url: "https://example.org/x", name: "One", kind: .ruleGroup)
        do {
            _ = try await store.mirror.addSubscription(url: "https://example.org/y", name: "one", kind: .ruleGroup)
            XCTFail("duplicate name")
        } catch {}
        let local = makeStore()
        do {
            _ = try await local.mirror.addSubscription(url: "https://example.org/x", name: "L", kind: .blocklist)
            XCTFail("local mode")
        } catch { XCTAssertTrue(String(describing: error).contains("policy service")) }
        store.settings.security.allowRuleEditing = false
        do {
            _ = try await store.mirror.addSubscription(url: "https://example.org/z", name: "Locked", kind: .blocklist)
            XCTFail("locked")
        } catch { XCTAssertEqual(error as? StoreError, .locked) }
    }
    func testRefusalReasonsAreInPlainWords() {
        XCTAssertTrue(ServiceText.describe(.unauthorized).contains("administrator"))
        XCTAssertTrue(ServiceText.describe(.invalid("process-running")).contains("still running"))
        XCTAssertTrue(ServiceText.describe(.invalid("statistics-rollback-detected")).contains("rollback"))
        XCTAssertTrue(ServiceText.describe(.invalid("statistics-unavailable")).contains("could not be opened"))
        XCTAssertTrue(ServiceText.describe(.invalid("Invalid hostname for r1")).contains("Invalid hostname for r1"))
        XCTAssertTrue(ServiceText.describe(.revisionConflict(current: 3)).contains("changed elsewhere"))
    }
}

extension FakeBackend {
    func setActiveProfileFromOutside(_ id: String?) {
        activeProfileID = id
        profileState = ActiveProfileState(profileID: id, source: .automatic, persisted: true)
    }
}
