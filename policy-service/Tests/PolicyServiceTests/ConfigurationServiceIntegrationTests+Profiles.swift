import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import PolicyService

/// The persisted active profile and the network-driven profile switching.
extension ConfigurationServiceIntegrationTests {
    func setSettings(_ h: ServiceHarness, _ data: Data) async throws {
        let current = await h.configuration.settings()
        _ = try await h.configuration.updateSettings(SettingsChange(expectedRevision: current.revision, data: data))
    }

    func networkSnapshot(_ ssid: String? = nil, gateway: String? = nil, router: String? = nil, satisfied: Bool = true) -> NetworkSnapshot {
        NetworkSnapshot(
            satisfied: satisfied, interfaceName: "en0", interfaceKind: .wifi, gateway: gateway, routerHardwareAddress: router, ssid: ssid,
            observedAt: Date(timeIntervalSince1970: 1_800_000_000))
    }

    func profileSettings(_ profiles: String) -> Data { Data(#"{"schema":1,"settings":{"profiles":{\#(profiles)}}}"#.utf8) }

    @Test("active profile is saved encrypted and restored after a restart")
    func activeProfileIsSavedEncryptedAndRestoredAfterARestart() async throws {
        let first = try await ServiceHarness.make(profiles: [work, home])
        let agent = first.connectAgent()
        let initial = try await first.agentDecode(ActiveProfileState.self, agent) { $0.activeProfile(withReply: $1) }
        #expect(initial.profileID == nil)
        #expect(initial.source == .startup)
        let payload = try WireCoding.encoder.encode(ActiveProfileChange(profileID: "work"))
        let state = try await first.agentDecode(ActiveProfileState.self, agent) { $0.setActiveProfile(payload: payload, withReply: $1) }
        #expect(state.profileID == "work")
        #expect(state.source == .manual)
        #expect(state.persisted)
        #expect(state.changedAt != nil)
        let unknown = try WireCoding.encoder.encode(ActiveProfileChange(profileID: "ghost"))
        await expectFailure(.invalid("Unknown profile")) { _ = try await first.agentCall(agent) { $0.setActiveProfile(payload: unknown, withReply: $1) } }
        let raw = try Data(contentsOf: first.directory.appendingPathComponent("state.enc"))
        #expect(!(String(decoding: raw, as: UTF8.self).contains("work")), "the state file is encrypted")
        await first.shutdown()

        // Restart: nothing is told to the service; the saved profile applies to new flows (silent deny) and is reported.
        let second = try await ServiceHarness.make(restarting: first)
        let restored = await second.configuration.activeProfileState()
        #expect(restored.profileID == "work")
        #expect(restored.source == .restored)
        let flow = try await second.admit(second.connectProvider(), address: "198.51.100.3")
        #expect(flow.evaluation.decision?.action == .deny, "the restored profile's silent-deny mode is in force before any client connects")
        let snapshot = await second.configuration.snapshot()
        #expect(snapshot.activeProfileID == "work")
        #expect(snapshot.effectiveMode == .silentDeny)
        // The saved choice beats the host's starting profile; clearing it is saved too.
        let cleared = try await second.configuration.setActiveProfile(nil)
        #expect(cleared.profileID == nil)
        await second.shutdown()
        let third = try await ServiceHarness.make(restarting: first, activeProfileID: "home")
        let afterClear = await third.configuration.activeProfileState()
        #expect(afterClear.profileID == nil, "an explicit 'no profile' is remembered over the host's starting profile")
        await third.shutdown()
    }

    /// A state file that cannot be written does not undo or refuse a switch: the profile is in force and reported as not persisted.
    @Test("a switch whose state cannot be saved still applies and says it is not persisted")
    func aSwitchWhoseStateCannotBeSavedStillAppliesAndSaysItIsNotPersisted() async throws {
        let h = try await ServiceHarness.make(profiles: [work, home])
        let saved = try await h.configuration.setActiveProfile("work")
        #expect(saved.persisted)
        let file = h.directory.appendingPathComponent("state.enc")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        let unsaved = try await h.configuration.setActiveProfile("home")
        #expect(unsaved.profileID == "home")
        #expect(unsaved.source == .manual)
        #expect(!unsaved.persisted)
        let reported = await h.configuration.activeProfileState()
        #expect(!reported.persisted)
        let snapshot = await h.configuration.snapshot()
        #expect(snapshot.effectiveMode == .silentAllow, "the home profile's mode is in force")
        await h.shutdown()
    }

    @Test("deleted profile is not restored and the configuration operation is saved too")
    func deletedProfileIsNotRestoredAndTheConfigurationOperationIsSavedToo() async throws {
        let first = try await ServiceHarness.make(profiles: [work, home])
        let agent = first.connectAgent()
        // The configuration operation `setActiveProfile` is persisted too (it used to be runtime only).
        let revision = await first.configuration.revisions().revision
        let result = try await first.configuration.apply(ConfigurationChange(expectedRevision: revision, operations: [.setActiveProfile("home")]))
        #expect(result.revision == revision, "still no configuration revision for a profile switch")
        await first.shutdown()
        let second = try await ServiceHarness.make(restarting: first)
        let restored = await second.configuration.activeProfileState()
        #expect(restored.profileID == "home")
        // Delete the profile (nothing references it), restart: it falls back to none instead of failing.
        let current = await second.configuration.revisions().revision
        _ = try await second.configuration.apply(ConfigurationChange(expectedRevision: current, operations: [.deleteProfile(id: "home")]))
        let afterDelete = await second.configuration.activeProfileState()
        #expect(afterDelete.profileID == nil)
        _ = agent
        await second.shutdown()
        let third = try await ServiceHarness.make(restarting: first)
        let again = await third.configuration.activeProfileState()
        #expect(again.profileID == nil)
        await third.shutdown()
    }

    @Test("state written with the wrong key is rejected at startup")
    func stateWrittenWithTheWrongKeyIsRejectedAtStartup() async throws {
        let first = try await ServiceHarness.make(profiles: [work])
        _ = try await first.configuration.setActiveProfile("work")
        await first.shutdown()
        // The service refuses to start on state it cannot authenticate rather than quietly dropping the profile.
        let token = EncryptedSettingsStore(
            url: first.directory.appendingPathComponent("state.enc"), keys: StaticKeys(9), keyIdentifier: "k1", format: EncryptedSettingsStore.stateFormat)
        await #expect(throws: (any Error).self, "Opened with the wrong key") {
            _ = try await token.load()
        }
        try? FileManager.default.removeItem(at: first.directory)
    }

    @Test("network changes switch the profile and are saved and announced")
    func networkChangesSwitchTheProfileAndAreSavedAndAnnounced() async throws {
        let h = try await ServiceHarness.make(profiles: [work, home, cafe])
        let recorder = ChangeRecorder()
        let agent = h.connectAgent(receiver: recorder)
        _ = try await h.agentCall(agent) { $0.subscribeToChanges(withReply: $1) }
        // Automatic switching is off: the observation is recorded, nothing switches.
        var status = try await h.configuration.networkChanged(networkSnapshot("Office"))
        #expect(status.outcome == .disabled)
        var active = await h.configuration.activeProfileState()
        #expect(active.profileID == nil)
        try await setSettings(h, profileSettings(#""automaticSwitching":true"#))
        // Turning it on re-evaluates the last network at once.
        active = await h.configuration.activeProfileState()
        #expect(active.profileID == "work")
        #expect(active.source == .automatic)
        recorder.clear()
        // A different Wi-Fi network with a matching gateway.
        status = try await h.configuration.networkChanged(networkSnapshot("Guest", gateway: "192.168.1.1", router: homeRouter))
        #expect(status.outcome == .switched)
        #expect(status.matchedProfileID == "home")
        #expect(status.switchedAt != nil)
        // A hint from the earlier switch can still be in flight after `clear()`, so wait for one that already carries the new state.
        let announced = await recorder.waitFor { recorder in
            recorder.contains(.network) && recorder.contains(.activeProfile) && recorder.received.last?.state?.activeProfileID == "home"
        }
        #expect(announced)
        #expect(recorder.received.last?.state?.activeProfileID == "home")
        // The same network again changes nothing.
        status = try await h.configuration.networkChanged(networkSnapshot("Guest", gateway: "192.168.1.1", router: homeRouter))
        #expect(status.outcome == .unchanged)
        // A transient offline moment never switches (and does not forget the profile).
        status = try await h.configuration.networkChanged(networkSnapshot(satisfied: false))
        #expect(status.outcome == .offline)
        active = await h.configuration.activeProfileState()
        #expect(active.profileID == "home")
        // Unknown network: left alone with "ask" (the app shows its new-network alert from the status)...
        status = try await h.configuration.networkChanged(networkSnapshot("Airport"))
        #expect(status.outcome == .noMatch)
        #expect(status.matchedProfileID == nil)
        active = await h.configuration.activeProfileState()
        #expect(active.profileID == "home")
        // ...or the named profile with "activate".
        try await setSettings(h, profileSettings(#""automaticSwitching":true,"unknownNetwork":"activate","unknownNetworkProfileID":"cafe""#))
        let networkStatus = try await h.agentDecode(NetworkStatus.self, agent) { $0.networkStatus(withReply: $1) }
        #expect(networkStatus.outcome == .unknownNetworkProfile)
        #expect(networkStatus.snapshot?.ssid == "Airport")
        active = try await h.agentDecode(ActiveProfileState.self, agent) { $0.activeProfile(withReply: $1) }
        #expect(active.profileID == "cafe")
        #expect(active.source == .automatic)
        // The profile's mode is applied to new flows.
        let mode = await h.configuration.snapshot().effectiveMode
        #expect(mode == .interactive)
        // A person's choice stands until the network changes again.
        _ = try await h.configuration.setActiveProfile("home")
        active = await h.configuration.activeProfileState()
        #expect(active.source == .manual)
        status = try await h.configuration.networkChanged(networkSnapshot("Office"))
        #expect(status.matchedProfileID == "work")
        await h.shutdown()
        // The last network and the profile are still there after a restart.
        let again = try await ServiceHarness.make(restarting: h)
        let restored = await again.configuration.activeProfileState()
        #expect(restored.profileID == "work")
        let last = await again.configuration.networkStatus()
        #expect(last.snapshot?.ssid == "Office")
        #expect(last.outcome == .switched)
        await again.shutdown()
    }

    @Test("an unknown network turns the profile off when it is to")
    func anUnknownNetworkTurnsTheProfileOff() async throws {
        let h = try await ServiceHarness.make(profiles: [work])
        let recorder = ChangeRecorder()
        let agent = h.connectAgent(receiver: recorder)
        _ = try await h.agentCall(agent) { $0.subscribeToChanges(withReply: $1) }
        try await setSettings(h, profileSettings(#""automaticSwitching":true,"unknownNetwork":"deactivate""#))
        _ = try await h.configuration.networkChanged(networkSnapshot("Office"))
        var active = await h.configuration.activeProfileState()
        #expect(active.profileID == "work")
        // Offline is no network, so nothing is turned off.
        var status = try await h.configuration.networkChanged(networkSnapshot(satisfied: false))
        #expect(status.outcome == .offline)
        active = await h.configuration.activeProfileState()
        #expect(active.profileID == "work")
        let announced = await recorder.waitFor { $0.received.last?.state?.activeProfileID == "work" }
        #expect(announced)
        recorder.clear()
        status = try await h.configuration.networkChanged(networkSnapshot("Airport"))
        #expect(status.outcome == .unknownNetworkProfile)
        #expect(status.matchedProfileID == nil)
        let switchedAt = try #require(status.switchedAt)
        active = await h.configuration.activeProfileState()
        #expect(active.profileID == nil)
        #expect(active.source == .automatic)
        #expect(active.changedAt == switchedAt)
        let mode = await h.configuration.snapshot().effectiveMode
        #expect(mode == .interactive, "the profile's silent-deny mode went with it")
        let turnedOff = await recorder.waitFor { recorder in
            recorder.contains(.network) && recorder.contains(.activeProfile) && recorder.received.last?.state?.activeProfileID == nil
        }
        #expect(turnedOff)
        // The next unknown network finds nothing to turn off.
        status = try await h.configuration.networkChanged(networkSnapshot("Station"))
        #expect(status.outcome == .unchanged)
        #expect(status.switchedAt == switchedAt)
        await h.shutdown()
    }

    /// What the app writes for "Do Nothing" and "Turn the Profile Off". The service acts on it alone, whatever the general setting says.
    @Test("the answer for one network goes before the setting for unknown networks, and a linked profile before both")
    func theAnswerForOneNetworkGoesFirst() async throws {
        let h = try await ServiceHarness.make(profiles: [work, home])
        let answers = """
            "rememberedNetworks":[{"network":{"wifiSSID":"Airport"},"action":"deactivate"},{"network":{"wifiSSID":"Station"},"action":"nothing"},\
            {"network":{"wifiSSID":"Office"},"action":"deactivate"}]
            """
        try await setSettings(h, profileSettings(#""automaticSwitching":true,"unknownNetwork":"ask",\#(answers)"#))
        _ = try await h.configuration.setActiveProfile("home")
        var status = try await h.configuration.networkChanged(networkSnapshot("Station"))
        #expect(status.outcome == .noMatch)
        var active = await h.configuration.activeProfileState()
        #expect(active.profileID == "home", "do nothing")
        status = try await h.configuration.networkChanged(networkSnapshot("Airport"))
        #expect(status.outcome == .unknownNetworkProfile)
        active = await h.configuration.activeProfileState()
        #expect(active.profileID == nil, "turned off at the join")
        #expect(active.source == .automatic)
        status = try await h.configuration.networkChanged(networkSnapshot("Office"))
        #expect(status.matchedProfileID == "work", "a network linked to a profile turns it on")
        // The general setting would turn "home" on, and leaves the answered network alone.
        try await setSettings(
            h, profileSettings(#""automaticSwitching":true,"unknownNetwork":"activate","unknownNetworkProfileID":"home",\#(answers)"#))
        _ = try await h.configuration.networkChanged(networkSnapshot("Station"))
        active = await h.configuration.activeProfileState()
        #expect(active.profileID == "work")
        status = try await h.configuration.networkChanged(networkSnapshot("Elsewhere"))
        #expect(status.matchedProfileID == "home")
        await h.shutdown()
    }

    @Test("gateway fingerprint and most specific match decide")
    func gatewayFingerprintAndMostSpecificMatchDecide() async throws {
        let specific = Profile(
            id: "specific", name: "Specific", mode: .silentDeny, priority: 0, networks: [NetworkMatch(networkFingerprint: "gw:10.0.0.1", wifiSSID: "Net")])
        let loose = Profile(id: "loose", name: "Loose", mode: .silentAllow, priority: 0, networks: [NetworkMatch(wifiSSID: "Net")])
        let h = try await ServiceHarness.make(profiles: [specific, loose])
        defer { Task { await h.shutdown() } }
        try await setSettings(h, profileSettings(#""automaticSwitching":true"#))
        #expect(networkSnapshot("Net", gateway: "10.0.0.1").context.networkFingerprint == "gw:10.0.0.1")
        var status = try await h.configuration.networkChanged(networkSnapshot("Net", gateway: "10.0.0.1"))
        #expect(status.matchedProfileID == "specific")
        status = try await h.configuration.networkChanged(networkSnapshot("Net", gateway: "10.0.0.2"))
        #expect(status.matchedProfileID == "loose")
        await h.shutdown()
    }

    /// F-14: without a Wi-Fi name the address was all that told networks apart.
    @Test("a router with the same address opens a profile only when it is the linked one, and answers follow the same rule")
    func anotherRouterWithTheSameAddressOpensNothing() async throws {
        let old = Profile(id: "old", name: "Old", mode: .silentAllow, networks: [NetworkMatch(networkFingerprint: "gw:10.0.0.1")])
        let h = try await ServiceHarness.make(profiles: [work, home, old])
        try await setSettings(
            h,
            profileSettings(
                """
                "automaticSwitching":true,"unknownNetwork":"deactivate","rememberedNetworks":[\
                {"network":{"networkFingerprint":"gw:10.0.0.9"},"action":"nothing"},\
                {"network":{"networkFingerprint":"gw:10.0.0.8","routerHardwareAddress":"\(homeRouter)"},"action":"nothing"}]
                """))
        func active(on snapshot: NetworkSnapshot) async throws -> String? {
            _ = try await h.configuration.networkChanged(networkSnapshot("Office"))
            _ = try await h.configuration.networkChanged(snapshot)
            return await h.configuration.activeProfileState().profileID
        }
        #expect(try await active(on: networkSnapshot(gateway: "192.168.1.1", router: homeRouter)) == "home")
        #expect(try await active(on: networkSnapshot(gateway: "192.168.1.1", router: "10:00:00:00:00:99")) == nil, "the café")
        #expect(try await active(on: networkSnapshot(gateway: "192.168.1.1")) == nil, "not known yet")
        #expect(try await active(on: networkSnapshot(gateway: "10.0.0.1", router: homeRouter)) == nil, "an entry by the address alone")
        #expect(try await active(on: networkSnapshot(gateway: "10.0.0.8", router: homeRouter)) == "work", "this answer leaves the profile alone")
        #expect(try await active(on: networkSnapshot(gateway: "10.0.0.9", router: homeRouter)) == nil, "an answer by the address alone")
        await h.shutdown()
    }

    @Test("profile switching by a standard user follows the allow switching setting")
    func profileSwitchingByAStandardUserFollowsTheAllowSwitchingSetting() async throws {
        let h = try await ServiceHarness.make(profiles: [work], writers: [me &+ 1])
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent()
        let payload = try WireCoding.encoder.encode(ActiveProfileChange(profileID: "work"))
        let state = try await h.agentDecode(ActiveProfileState.self, agent) { $0.setActiveProfile(payload: payload, withReply: $1) }
        #expect(state.profileID == "work", "profile switching is allowed by default")
        try await setSettings(h, Data(#"{"schema":1,"settings":{"security":{"allowProfileSwitching":false}}}"#.utf8))
        let clear = try WireCoding.encoder.encode(ActiveProfileChange(profileID: nil))
        await expectFailure(.unauthorized) { _ = try await h.agentCall(agent) { $0.setActiveProfile(payload: clear, withReply: $1) } }
        await h.shutdown()
    }
}
