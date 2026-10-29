import XCTest
import Foundation
import PolicyCore
@testable import PolicyService
import PolicyWire

/// Persisted active profile, network-driven switching and the subscription RPCs.
final class ProfileAndSubscriptionTests: XCTestCase, @unchecked Sendable {
    private func expectFailure(_ expected: ServiceReplyError, _ body: () async throws -> Void, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            try await body()
            XCTFail("Expected \(expected)", file: file, line: line)
        } catch let error as ServiceReplyError { XCTAssertEqual(error, expected, file: file, line: line) } catch {
            XCTFail("Unexpected \(error)", file: file, line: line)
        }
    }
    private var me: UInt32 { geteuid() }
    private let work = Profile(id: "work", name: "Work", mode: .silentDeny, priority: 1, networks: [NetworkMatch(wifiSSID: "Office")])
    private let home = Profile(id: "home", name: "Home", mode: .silentAllow, priority: 0, networks: [NetworkMatch(networkFingerprint: "gw:192.168.1.1")])
    private let cafe = Profile(id: "cafe", name: "Cafe", mode: .interactive, priority: 0, networks: [])
    private func settings(_ profiles: String) -> Data { Data(#"{"schema":1,"settings":{"profiles":{\#(profiles)}}}"#.utf8) }
    private func setSettings(_ h: ServiceHarness, _ data: Data) async throws {
        let current = await h.configuration.settings()
        _ = try await h.configuration.updateSettings(SettingsChange(expectedRevision: current.revision, data: data))
    }
    private func snapshot(_ ssid: String? = nil, gateway: String? = nil, satisfied: Bool = true) -> NetworkSnapshot {
        NetworkSnapshot(
            satisfied: satisfied, interfaceName: "en0", interfaceKind: .wifi, gateway: gateway, ssid: ssid,
            observedAt: Date(timeIntervalSince1970: 1_800_000_000))
    }

    // MARK: persisted active profile

    func testActiveProfileIsSavedEncryptedAndRestoredAfterARestart() async throws {
        let first = try await ServiceHarness.make(profiles: [work, home])
        let agent = first.connectAgent()
        let initial = try await first.agentDecode(ActiveProfileState.self, agent) { $0.activeProfile(withReply: $1) }
        XCTAssertNil(initial.profileID)
        XCTAssertEqual(initial.source, .startup)
        let payload = try WireCoding.encoder.encode(ActiveProfileChange(profileID: "work"))
        let state = try await first.agentDecode(ActiveProfileState.self, agent) { $0.setActiveProfile(payload: payload, withReply: $1) }
        XCTAssertEqual(state.profileID, "work")
        XCTAssertEqual(state.source, .manual)
        XCTAssertTrue(state.persisted)
        XCTAssertNotNil(state.changedAt)
        let unknown = try WireCoding.encoder.encode(ActiveProfileChange(profileID: "ghost"))
        await expectFailure(.invalid("Unknown profile")) { _ = try await first.agentCall(agent) { $0.setActiveProfile(payload: unknown, withReply: $1) } }
        let raw = try Data(contentsOf: first.directory.appendingPathComponent("state.enc"))
        XCTAssertFalse(String(decoding: raw, as: UTF8.self).contains("work"), "the state file is encrypted")
        await first.shutdown(keepFiles: true)

        // Restart: nothing is told to the service; the saved profile applies to new flows (silent deny) and is reported.
        let second = try await ServiceHarness.make(directory: first.directory)
        let restored = await second.configuration.activeProfileState()
        XCTAssertEqual(restored.profileID, "work")
        XCTAssertEqual(restored.source, .restored)
        let flow = try await second.admit(second.connectProvider(), address: "198.51.100.3")
        XCTAssertEqual(flow.evaluation.decision?.action, .deny, "the restored profile's silent-deny mode is in force before any client connects")
        let snapshot = await second.configuration.snapshot()
        XCTAssertEqual(snapshot.activeProfileID, "work")
        XCTAssertEqual(snapshot.effectiveMode, .silentDeny)
        // The saved choice beats the host's starting profile; clearing it is saved too.
        let cleared = try await second.configuration.setActiveProfile(nil)
        XCTAssertNil(cleared.profileID)
        await second.shutdown(keepFiles: true)
        let third = try await ServiceHarness.make(directory: first.directory, activeProfileID: "home")
        let afterClear = await third.configuration.activeProfileState()
        XCTAssertNil(afterClear.profileID, "an explicit 'no profile' is remembered over the host's starting profile")
        await third.shutdown()
    }

    /// A state file that cannot be written does not undo or refuse a switch: the profile is in force and reported as not persisted.
    func testASwitchWhoseStateCannotBeSavedStillAppliesAndSaysItIsNotPersisted() async throws {
        let h = try await ServiceHarness.make(profiles: [work, home])
        let saved = try await h.configuration.setActiveProfile("work")
        XCTAssertTrue(saved.persisted)
        let file = h.directory.appendingPathComponent("state.enc")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        let unsaved = try await h.configuration.setActiveProfile("home")
        XCTAssertEqual(unsaved.profileID, "home")
        XCTAssertEqual(unsaved.source, .manual)
        XCTAssertFalse(unsaved.persisted)
        let reported = await h.configuration.activeProfileState()
        XCTAssertFalse(reported.persisted)
        let snapshot = await h.configuration.snapshot()
        XCTAssertEqual(snapshot.effectiveMode, .silentAllow, "the home profile's mode is in force")
        await h.shutdown()
    }

    func testDeletedProfileIsNotRestoredAndTheConfigurationOperationIsSavedToo() async throws {
        let first = try await ServiceHarness.make(profiles: [work, home])
        let agent = first.connectAgent()
        // The configuration operation `setActiveProfile` is persisted too (it used to be runtime only).
        let revision = await first.configuration.revisions().revision
        let result = try await first.configuration.apply(ConfigurationChange(expectedRevision: revision, operations: [.setActiveProfile("home")]))
        XCTAssertEqual(result.revision, revision, "still no configuration revision for a profile switch")
        await first.shutdown(keepFiles: true)
        let second = try await ServiceHarness.make(directory: first.directory)
        let restored = await second.configuration.activeProfileState()
        XCTAssertEqual(restored.profileID, "home")
        // Delete the profile (nothing references it), restart: it falls back to none instead of failing.
        let current = await second.configuration.revisions().revision
        _ = try await second.configuration.apply(ConfigurationChange(expectedRevision: current, operations: [.deleteProfile(id: "home")]))
        let afterDelete = await second.configuration.activeProfileState()
        XCTAssertNil(afterDelete.profileID)
        _ = agent
        await second.shutdown(keepFiles: true)
        let third = try await ServiceHarness.make(directory: first.directory)
        let again = await third.configuration.activeProfileState()
        XCTAssertNil(again.profileID)
        await third.shutdown()
    }

    func testStateWrittenWithTheWrongKeyIsRejectedAtStartup() async throws {
        let first = try await ServiceHarness.make(profiles: [work])
        _ = try await first.configuration.setActiveProfile("work")
        await first.shutdown(keepFiles: true)
        // The service refuses to start on state it cannot authenticate rather than quietly dropping the profile.
        let token = EncryptedSettingsStore(
            url: first.directory.appendingPathComponent("state.enc"), keys: StaticKeys(9), keyIdentifier: "k1", format: EncryptedSettingsStore.stateFormat)
        do {
            _ = try await token.load()
            XCTFail("Opened with the wrong key")
        } catch {}
        try? FileManager.default.removeItem(at: first.directory)
    }

    // MARK: network-driven switching

    func testNetworkChangesSwitchTheProfileAndAreSavedAndAnnounced() async throws {
        let h = try await ServiceHarness.make(profiles: [work, home, cafe])
        let recorder = ChangeRecorder()
        let agent = h.connectAgent(receiver: recorder)
        _ = try await h.agentCall(agent) { $0.subscribeToChanges(withReply: $1) }
        // Automatic switching is off: the observation is recorded, nothing switches.
        var status = try await h.configuration.networkChanged(snapshot("Office"))
        XCTAssertEqual(status.outcome, .disabled)
        var active = await h.configuration.activeProfileState()
        XCTAssertNil(active.profileID)
        try await setSettings(h, settings(#""automaticSwitching":true"#))
        // Turning it on re-evaluates the last network at once.
        active = await h.configuration.activeProfileState()
        XCTAssertEqual(active.profileID, "work")
        XCTAssertEqual(active.source, .automatic)
        recorder.clear()
        // A different Wi-Fi network with a matching gateway.
        status = try await h.configuration.networkChanged(snapshot("Guest", gateway: "192.168.1.1"))
        XCTAssertEqual(status.outcome, .switched)
        XCTAssertEqual(status.matchedProfileID, "home")
        XCTAssertNotNil(status.switchedAt)
        // A hint from the earlier switch can still be in flight after `clear()`, so wait for one that already carries the new state.
        let announced = await recorder.waitFor { recorder in
            recorder.contains(.network) && recorder.contains(.activeProfile) && recorder.received.last?.state?.activeProfileID == "home"
        }
        XCTAssertTrue(announced)
        XCTAssertEqual(recorder.received.last?.state?.activeProfileID, "home")
        // The same network again changes nothing.
        status = try await h.configuration.networkChanged(snapshot("Guest", gateway: "192.168.1.1"))
        XCTAssertEqual(status.outcome, .unchanged)
        // A transient offline moment never switches (and does not forget the profile).
        status = try await h.configuration.networkChanged(snapshot(satisfied: false))
        XCTAssertEqual(status.outcome, .offline)
        active = await h.configuration.activeProfileState()
        XCTAssertEqual(active.profileID, "home")
        // Unknown network: left alone with "ask" (the app shows its new-network alert from the status)...
        status = try await h.configuration.networkChanged(snapshot("Airport"))
        XCTAssertEqual(status.outcome, .noMatch)
        XCTAssertNil(status.matchedProfileID)
        active = await h.configuration.activeProfileState()
        XCTAssertEqual(active.profileID, "home")
        // ...or the named profile with "activate".
        try await setSettings(h, settings(#""automaticSwitching":true,"unknownNetwork":"activate","unknownNetworkProfileID":"cafe""#))
        let networkStatus = try await h.agentDecode(NetworkStatus.self, agent) { $0.networkStatus(withReply: $1) }
        XCTAssertEqual(networkStatus.outcome, .unknownNetworkProfile)
        XCTAssertEqual(networkStatus.snapshot?.ssid, "Airport")
        active = try await h.agentDecode(ActiveProfileState.self, agent) { $0.activeProfile(withReply: $1) }
        XCTAssertEqual(active.profileID, "cafe")
        XCTAssertEqual(active.source, .automatic)
        // The profile's mode is applied to new flows.
        let mode = await h.configuration.snapshot().effectiveMode
        XCTAssertEqual(mode, .interactive)
        // A person's choice stands until the network changes again.
        _ = try await h.configuration.setActiveProfile("home")
        active = await h.configuration.activeProfileState()
        XCTAssertEqual(active.source, .manual)
        status = try await h.configuration.networkChanged(snapshot("Office"))
        XCTAssertEqual(status.matchedProfileID, "work")
        await h.shutdown(keepFiles: true)
        // The last network and the profile are still there after a restart.
        let again = try await ServiceHarness.make(directory: h.directory)
        let restored = await again.configuration.activeProfileState()
        XCTAssertEqual(restored.profileID, "work")
        let last = await again.configuration.networkStatus()
        XCTAssertEqual(last.snapshot?.ssid, "Office")
        XCTAssertEqual(last.outcome, .switched)
        await again.shutdown()
    }

    func testGatewayFingerprintAndMostSpecificMatchDecide() async throws {
        let specific = Profile(
            id: "specific", name: "Specific", mode: .silentDeny, priority: 0, networks: [NetworkMatch(networkFingerprint: "gw:10.0.0.1", wifiSSID: "Net")])
        let loose = Profile(id: "loose", name: "Loose", mode: .silentAllow, priority: 0, networks: [NetworkMatch(wifiSSID: "Net")])
        let h = try await ServiceHarness.make(profiles: [specific, loose])
        defer { Task { await h.shutdown() } }
        try await setSettings(h, settings(#""automaticSwitching":true"#))
        XCTAssertEqual(snapshot("Net", gateway: "10.0.0.1").context.networkFingerprint, "gw:10.0.0.1")
        var status = try await h.configuration.networkChanged(snapshot("Net", gateway: "10.0.0.1"))
        XCTAssertEqual(status.matchedProfileID, "specific")
        status = try await h.configuration.networkChanged(snapshot("Net", gateway: "10.0.0.2"))
        XCTAssertEqual(status.matchedProfileID, "loose")
        await h.shutdown()
    }

    func testProfileSwitchingByAStandardUserFollowsTheAllowSwitchingSetting() async throws {
        let h = try await ServiceHarness.make(profiles: [work], writers: [me &+ 1])
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent()
        let payload = try WireCoding.encoder.encode(ActiveProfileChange(profileID: "work"))
        let state = try await h.agentDecode(ActiveProfileState.self, agent) { $0.setActiveProfile(payload: payload, withReply: $1) }
        XCTAssertEqual(state.profileID, "work", "profile switching is allowed by default")
        try await setSettings(h, Data(#"{"schema":1,"settings":{"security":{"allowProfileSwitching":false}}}"#.utf8))
        let clear = try WireCoding.encoder.encode(ActiveProfileChange(profileID: nil))
        await expectFailure(.unauthorized) { _ = try await h.agentCall(agent) { $0.setActiveProfile(payload: clear, withReply: $1) } }
        await h.shutdown()
    }

    // MARK: subscriptions

    func testSubscriptionRPCsReachTheHostManagerAndAreWritesForAdministrators() async throws {
        let fake = FakeSubscriptions()
        let h = try await ServiceHarness.make(subscriptions: fake)
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent()
        let none = try await h.agentDecode([SubscriptionInfo].self, agent) { $0.subscriptions(withReply: $1) }
        XCTAssertTrue(none.isEmpty)
        let descriptor = SubscriptionDescriptor(
            id: "ads", url: "https://lists.example.com/ads.txt", kind: .blocklist, groupID: "ads-group", updateIntervalSeconds: 3600)
        let add = try WireCoding.encoder.encode(descriptor)
        let added = try await h.agentDecode(SubscriptionInfo.self, agent) { $0.addSubscription(payload: add, withReply: $1) }
        XCTAssertEqual(added.descriptor, descriptor)
        XCTAssertEqual(added.phase, .neverUpdated)
        await expectFailure(.invalid("Duplicate online list id")) { _ = try await h.agentCall(agent) { $0.addSubscription(payload: add, withReply: $1) } }
        let insecure = try WireCoding.encoder.encode(SubscriptionDescriptor(id: "x", url: "http://lists.example.com/x", kind: .blocklist, groupID: "g"))
        await expectFailure(.invalid("Online list addresses must use HTTPS")) {
            _ = try await h.agentCall(agent) { $0.addSubscription(payload: insecure, withReply: $1) }
        }
        let off = try WireCoding.encoder.encode(SubscriptionActivation(id: "ads", active: false))
        let disabled = try await h.agentDecode(SubscriptionInfo.self, agent) { $0.setSubscriptionActive(payload: off, withReply: $1) }
        XCTAssertEqual(disabled.phase, .disabled)
        XCTAssertFalse(disabled.descriptor.active)
        let monthly = try WireCoding.encoder.encode(SubscriptionScheduleChange(id: "ads", updateIntervalSeconds: 2_592_000))
        let scheduled = try await h.agentDecode(SubscriptionInfo.self, agent) { $0.setSubscriptionSchedule?(payload: monthly, withReply: $1) }
        XCTAssertEqual(scheduled.descriptor.updateIntervalSeconds, 2_592_000)
        let update = try WireCoding.encoder.encode(SubscriptionUpdateRequest(id: "ads", force: true))
        let updated = try await h.agentDecode(SubscriptionUpdateResult.self, agent) { $0.updateSubscription(payload: update, withReply: $1) }
        XCTAssertEqual(updated.outcome, .updated)
        XCTAssertTrue(updated.applied)
        XCTAssertEqual(updated.info.ruleCount, 3)
        XCTAssertNotNil(updated.info.lastSuccess)
        let calls = await fake.updates
        XCTAssertEqual(calls.map(\.0), ["ads"])
        XCTAssertEqual(calls.map(\.1), [true])
        let remove = try WireCoding.encoder.encode(SubscriptionRemoval(id: "ads", deleteRules: true))
        _ = try await h.agentDecode(ConfigurationRevisions.self, agent) { $0.removeSubscription(payload: remove, withReply: $1) }
        let gone = try await h.agentDecode([SubscriptionInfo].self, agent) { $0.subscriptions(withReply: $1) }
        XCTAssertTrue(gone.isEmpty)
        await expectFailure(.invalid("Unknown online list")) { _ = try await h.agentCall(agent) { $0.updateSubscription(payload: update, withReply: $1) } }
        await h.shutdown()
    }

    func testSubscriptionWritesNeedAnAdministratorOrGlobalEditingAndAHostManager() async throws {
        let h = try await ServiceHarness.make(writers: [me &+ 1], subscriptions: FakeSubscriptions())
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent()
        let add = try WireCoding.encoder.encode(
            SubscriptionDescriptor(id: "ads", url: "https://lists.example.com/ads.txt", kind: .blocklist, groupID: "g"))
        // Reading is open to the pinned agent; writing is not.
        _ = try await h.agentDecode([SubscriptionInfo].self, agent) { $0.subscriptions(withReply: $1) }
        await expectFailure(.unauthorized) { _ = try await h.agentCall(agent) { $0.addSubscription(payload: add, withReply: $1) } }
        let current = await h.configuration.settings()
        _ = try await h.configuration.updateSettings(
            SettingsChange(expectedRevision: current.revision, data: Data(#"{"schema":1,"settings":{"security":{"allowGlobalRuleEditing":true}}}"#.utf8)))
        _ = try await h.agentCall(agent) { $0.addSubscription(payload: add, withReply: $1) }
        await h.shutdown()
        // A host without a scheduler answers unavailable.
        let bare = try await ServiceHarness.make()
        let connection = bare.connectAgent()
        await expectFailure(.unavailable) { _ = try await bare.agentCall(connection) { $0.subscriptions(withReply: $1) } }
        await bare.shutdown()
    }
}
