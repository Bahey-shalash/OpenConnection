import Foundation
import PolicyCore
import PolicyService
import PolicyWire
import Testing

@testable import DaemonHost

extension DaemonRuntimeIntegrationTests {
    @Test("network changes switch the profile and are saved and pushed to agents")
    func networkChangesSwitchTheProfileAndAreSavedAndPushedToAgents() async throws {
        let settings = #"{"schema":1,"settings":{"profiles":{"automaticSwitching":true}}}"#
        let h = try await host(profiles: [work, home], settingsJSON: settings, wifi: ["en0": "Office"])
        let recorder = Recorder()
        let agent = try connect(h, receiver: recorder)
        defer { agent.invalidate() }
        _ = try await agentCall(ChangeNotification.self, agent) { $0.subscribeToChanges(withReply: $1) }
        let started = h.source.starts
        #expect(started == 1)
        // The OS reports the office Wi-Fi: SSID from the Wi-Fi seam, profile matched by the existing network logic.
        h.source.emit(wifi("10.1.1.1"))
        await h.runtime.discovery?.idle()
        let switched = await h.runtime.configuration.activeProfileState().profileID
        #expect(switched == "work")
        let pushed = await recorder.waitFor { $0.contains(.activeProfile) && $0.contains(.network) }
        #expect(pushed)
        #expect(recorder.received.last?.state?.activeProfileID == "work")
        let state = try await agentCall(ActiveProfileState.self, agent) { $0.activeProfile(withReply: $1) }
        #expect(state.source == .automatic)
        let status = try await agentCall(NetworkStatus.self, agent) { $0.networkStatus(withReply: $1) }
        #expect(status.snapshot?.ssid == "Office")
        #expect(status.snapshot?.gateway == "10.1.1.1")
        #expect(status.snapshot?.interfaceName == "en0")
        #expect(status.outcome == .switched)
        // The same path again is not reported twice; a wired network with the home gateway switches to "home".
        h.source.emit(wifi("10.1.1.1"))
        h.source.emit(ObservedPath(satisfied: true, interfaceName: "en5", interfaceKind: .wired, gateway: "192.168.1.1"))
        await h.runtime.discovery?.idle()
        let atHome = await h.runtime.configuration.activeProfileState().profileID
        #expect(atHome == "home")
        let reported = await h.runtime.discovery?.reported
        #expect(reported == 2)
        // Going offline for a moment does not undo it.
        h.source.emit(ObservedPath(satisfied: false))
        await h.runtime.discovery?.idle()
        let afterOffline = await h.runtime.configuration.activeProfileState().profileID
        #expect(afterOffline == "home")
        try await h.runtime.stop()
        #expect(h.source.cancels == 1, "stopping the host stops the path monitor")

        // Restart: the profile comes back from the encrypted state before any network report.
        let again = try await host(existing: h, wifi: ["en0": "Office"])
        let restored = await again.runtime.configuration.activeProfileState()
        #expect(restored.profileID == "home")
        #expect(restored.source == .restored)
        let flow = Flow(
            id: "f", process: ProcessIdentity(path: "/usr/bin/curl"), userID: 501, direction: .outgoing, transport: .tcp, remoteAddress: "198.51.100.9",
            remotePort: 443, timestamp: again.clock.now)
        var admitted = flow
        admitted.loginSessionID = "s"
        guard case .decided(let decision) = try await again.runtime.policy.evaluate(admitted, principal: AgentPrincipal(userID: 501, sessionID: "s")) else {
            Issue.record("silent allow decides")
            return
        }
        #expect(decision.action == .allow, "the restored profile's mode applies at once")
        try await again.runtime.stop()
    }

    @Test("a café whose router has the address of the one at home does not open the home profile")
    func aCafeWithTheHomeAddressDoesNotOpenTheHomeProfile() async throws {
        let settings = #"{"schema":1,"settings":{"profiles":{"automaticSwitching":true,"unknownNetwork":"deactivate"}}}"#
        let h = try await host(profiles: [home], settingsJSON: settings)
        h.source.emit(wifi("192.168.1.1"))
        await h.runtime.discovery?.idle()
        #expect(await h.runtime.configuration.activeProfileState().profileID == "home")
        h.source.emit(ObservedPath(satisfied: false))
        h.routers["192.168.1.1"] = "10:00:00:00:00:02"
        h.source.emit(wifi("192.168.1.1"))
        await h.runtime.discovery?.idle()
        #expect(await h.runtime.configuration.activeProfileState().profileID == nil)
        #expect(await h.runtime.configuration.networkStatus().outcome == .unknownNetworkProfile)
        try await h.runtime.stop()
    }

    @Test("a profile linked to a VPN is on while the VPN is connected, and a VPN does not make a café the network at home")
    func aProfileFollowsAVPN() async throws {
        let settings = #"{"schema":1,"settings":{"profiles":{"automaticSwitching":true,"unknownNetwork":"deactivate"}}}"#
        let office = Profile(id: "office", name: "Office", mode: .silentDeny, networks: [NetworkMatch(vpnRemoteHostname: "office")])
        let h = try await host(profiles: [office, home], settingsJSON: settings)
        func active() async -> String? {
            await h.runtime.discovery?.idle()
            return await h.runtime.configuration.activeProfileState().profileID
        }
        h.routers["192.168.1.1"] = "10:00:00:00:00:02"
        h.source.emit(wifi("192.168.1.1"))
        #expect(await active() == nil)
        h.services.emit(vpns: [VPNConnection(name: "Another", server: "vpn.example")])
        #expect(await active() == nil)
        h.services.emit(vpns: [VPNConnection(name: "Office", server: "vpn.example")])
        #expect(await active() == "office")
        h.services.emit()
        #expect(await active() == nil)
        try await h.runtime.stop()
    }

    @Test("discovery only records while automatic switching is off and the host can disable it")
    func discoveryOnlyRecordsWhileAutomaticSwitchingIsOffAndTheHostCanDisableIt() async throws {
        let h = try await host(profiles: [work], wifi: ["en0": "Office"])
        h.source.emit(wifi("10.1.1.1"))
        await h.runtime.discovery?.idle()
        let recorded = await h.runtime.configuration.networkStatus().outcome
        #expect(recorded == .disabled)
        let none = await h.runtime.configuration.activeProfileState().profileID
        #expect(none == nil)
        try await h.runtime.stop()
        let off = try await host(extra: { $0["networkDiscoveryEnabled"] = false })
        #expect(off.runtime.discovery == nil)
        #expect(off.source.starts == 0)
        try await off.runtime.stop()
    }
}
