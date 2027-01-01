import Foundation
import PolicyCore
import PolicyWire
import SharedTestSupport
import Testing

@testable import PolicyService

/// The Focus of a person over the agent connection: what it puts in force, for whom, and what is left when it ends.
@Suite(.tags(.integration))
struct FocusIntegrationTests {
    private let work = Profile(id: "work", name: "Work", mode: .silentDeny, networks: [NetworkMatch(wifiSSID: "Office")])
    private let home = Profile(id: "home", name: "Home", mode: .silentAllow, networks: [NetworkMatch(wifiSSID: "Home")])
    private let me = geteuid()
    private var now: TimeInterval { Date().timeIntervalSince1970 }

    private func network(_ ssid: String) -> NetworkSnapshot {
        NetworkSnapshot(satisfied: true, interfaceName: "en0", interfaceKind: .wifi, ssid: ssid, observedAt: Date(timeIntervalSince1970: 1_800_000_000))
    }
    private func set(_ choice: FocusChoice, at time: TimeInterval, _ h: ServiceHarness, _ agent: NSXPCConnection) async throws -> FocusStatus {
        let payload = try WireCoding.encoder.encode(FocusChange(choice, at: time))
        return try await h.agentDecode(FocusStatus.self, agent) { $0.setFocus?(payload: payload, withReply: $1) }
    }
    private func setSettings(_ h: ServiceHarness, _ json: String) async throws {
        let revision = await h.configuration.settings().revision
        _ = try await h.configuration.updateSettings(SettingsChange(expectedRevision: revision, data: Data(#"{"schema":1,"settings":{\#(json)}}"#.utf8)))
    }
    /// The verdict about a connection of `user`, straight from the coordinator.
    private func action(_ h: ServiceHarness, user: UInt32) async throws -> Action? {
        var flow = h.manualFlow(UUID().uuidString, path: "/bin/a", instance: "p")
        flow.userID = user
        guard case .decided(let decision) = try await h.coordinator.evaluate(flow, principal: AgentPrincipal(userID: user, sessionID: h.sessionID)) else {
            return nil
        }
        return decision.action
    }

    @Test("a Focus brings its profile, for its person alone, and the network's profile of now is there when it ends")
    func aFocusBringsItsProfile() async throws {
        let h = try await ServiceHarness.make(profiles: [work, home])
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent()
        try await setSettings(h, #""profiles":{"automaticSwitching":true}"#)
        let start = now
        let status = try await set(FocusChoice(profileID: "work"), at: start, h, agent)
        #expect(status == FocusStatus(choice: FocusChoice(profileID: "work"), changedAt: start))
        var state = try await h.agentDecode(ActiveProfileState.self, agent) { $0.activeProfile(withReply: $1) }
        #expect(state.profileID == "work")
        #expect(state.source == .focus)
        #expect(state.chosenByHand == nil)
        let snapshot = try await h.agentDecode(ConfigurationSnapshot.self, agent) { $0.configuration(includeBlocklistRules: true, withReply: $1) }
        #expect(snapshot.effectiveMode == .silentDeny)
        #expect(try await action(h, user: me) == .deny)
        #expect(try await action(h, user: me + 1) == nil, "another person is asked as before")
        #expect(await h.configuration.snapshot(for: me + 1).activeProfileID == nil)
        #expect(try await action(h, user: 0) == .deny, "macOS's own services work for whoever has the Focus")

        // The network changes during the Focus: nothing moves for this person, and the other one gets the network's profile.
        let change = try await h.configuration.networkChanged(network("Home"))
        #expect(change.matchedProfileID == "home")
        #expect(change.outcome == .unchanged, "nothing the app has to tell about")
        #expect(change.switchedAt == nil)
        #expect(try await action(h, user: me) == .deny)
        #expect(try await action(h, user: me + 1) == .allow)
        _ = try await set(FocusChoice(), at: start + 0.001, h, agent)
        state = try await h.agentDecode(ActiveProfileState.self, agent) { $0.activeProfile(withReply: $1) }
        #expect(state.profileID == "home", "not what was in force before the Focus")
        #expect(state.source == .automatic)
        #expect(try await action(h, user: me) == .allow)
    }

    @Test("Block Everything goes before a Focus, and so does a choice by hand until it is taken back")
    func whatGoesBefore() async throws {
        let h = try await ServiceHarness.make(profiles: [work, home])
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent()
        _ = try await set(FocusChoice(profileID: "work"), at: now, h, agent)
        let chosen = try WireCoding.encoder.encode(ActiveProfileChange(profileID: "home"))
        var state = try await h.agentDecode(ActiveProfileState.self, agent) { $0.setActiveProfile(payload: chosen, withReply: $1) }
        #expect(state.profileID == "home")
        #expect(state.chosenByHand == true)
        #expect(try await action(h, user: me) == .allow)
        try await setSettings(h, #""general":{"blockAllTraffic":true}"#)
        #expect(try await action(h, user: me) == .deny)
        try await setSettings(h, #""general":{"blockAllTraffic":false}"#)
        let released = try WireCoding.encoder.encode(ActiveProfileChange.release)
        state = try await h.agentDecode(ActiveProfileState.self, agent) { $0.setActiveProfile(payload: released, withReply: $1) }
        #expect(state.profileID == "work")
        #expect(state.source == .focus)
        #expect(state.chosenByHand == nil)
    }

    @Test("a choice by hand ends in the next network that decides, and in none while networks choose nothing", arguments: [true, false])
    func howLongAChoiceByHandHolds(networksChoose: Bool) async throws {
        let h = try await ServiceHarness.make(profiles: [work, home, Profile(id: "own", name: "Own")])
        defer { Task { await h.shutdown() } }
        try await setSettings(h, #""profiles":{"automaticSwitching":\#(networksChoose)}"#)
        _ = try await set(FocusChoice(profileID: "work"), at: now, h, h.connectAgent())
        _ = try await h.configuration.setActiveProfile("own", as: ConfigurationActor(userID: me, isAdministrator: true))
        _ = try await h.configuration.networkChanged(network("Cafe"))
        #expect(await h.configuration.activeProfileState(for: me).profileID == "own", "nobody decided on this network")
        _ = try await h.configuration.networkChanged(network("Home"))
        #expect(await h.configuration.activeProfileState(for: me).profileID == (networksChoose ? "work" : "own"))
    }

    @Test("the same change twice and an old one arriving late do nothing, not even work")
    func duplicateAndLateChanges() async throws {
        let h = try await ServiceHarness.make(profiles: [work, home])
        defer { Task { await h.shutdown() } }
        let recorder = ChangeRecorder()
        let agent = h.connectAgent(receiver: recorder)
        _ = try await h.agentCall(agent) { $0.subscribeToChanges(withReply: $1) }
        let start = now
        let first = try await set(FocusChoice(profileID: "work", holdsQuestions: true), at: start, h, agent)
        await h.changes.flush()
        try await h.barrier(agent)
        recorder.clear()
        let policy = await h.coordinator.dnsBlockingRevision
        let file = try Data(contentsOf: h.directory.appendingPathComponent("state.enc"))
        #expect(try await set(FocusChoice(profileID: "work", holdsQuestions: true), at: start, h, agent) == first)
        #expect(try await set(FocusChoice(), at: start - 1, h, agent) == first, "the end of the last Focus, arriving late")
        #expect(try await set(FocusChoice(profileID: "work", holdsQuestions: true), at: start + 0.001, h, agent).choice == first.choice)
        await h.changes.flush()
        try await h.barrier(agent)
        #expect(recorder.received.isEmpty)
        #expect(await h.coordinator.dnsBlockingRevision == policy, "the rules were not worked out again")
        #expect(try Data(contentsOf: h.directory.appendingPathComponent("state.enc")) == file)
        // Holding questions alone leaves the rules as they are too.
        _ = try await set(FocusChoice(profileID: "work"), at: start + 0.002, h, agent)
        #expect(await h.coordinator.dnsBlockingRevision == policy)
    }

    @Test("held questions come over the connection once the Focus ended")
    func heldQuestions() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent()
        let start = now
        _ = try await set(FocusChoice(holdsQuestions: true), at: start, h, agent)
        let refused = try await h.admit(h.connectProvider(), address: "198.51.100.3")
        #expect(refused.evaluation.decision?.action == .deny)
        #expect(try await h.prompts(agent).isEmpty)
        let status = try await h.agentDecode(FocusStatus.self, agent) { $0.focusStatus?(withReply: $1) }
        #expect(status.heldQuestions == 1)
        #expect(try await h.agentDecode([Prompt].self, agent) { $0.takeHeldQuestions?(withReply: $1) }.isEmpty)
        _ = try await set(FocusChoice(), at: start + 0.001, h, agent)
        let review = try await h.agentDecode([Prompt].self, agent) { $0.takeHeldQuestions?(withReply: $1) }
        #expect(review.map(\.flow.remoteAddress) == ["198.51.100.3"])
        #expect(await h.configuration.currentPolicy().rules.isEmpty, "no rule came of it")
    }

    @Test("a restart keeps the Focus, and a build that knew none leaves a readable file")
    func aRestart() async throws {
        let first = try await ServiceHarness.make(profiles: [work, home])
        let agent = first.connectAgent()
        _ = try await first.configuration.setActiveProfile("home")
        _ = try await first.configuration.releaseActiveProfile(as: ConfigurationActor(userID: me, isAdministrator: true))
        let start = now
        _ = try await set(FocusChoice(profileID: "work", holdsQuestions: true), at: start, first, agent)
        await first.shutdown()
        let store = EncryptedSettingsStore(
            url: first.directory.appendingPathComponent("state.enc"), keys: StaticKeys(), keyIdentifier: "k1", format: EncryptedSettingsStore.stateFormat)
        let saved = try #require(try await store.load())
        let state = try WireCoding.decoder.decode(ServiceState.self, from: saved.data)
        #expect(state.activeProfileID == nil, "an older build finds the profile without the Focus")
        #expect(state.source != .focus, "and no word it does not know")

        let second = try await ServiceHarness.make(restarting: first)
        defer { Task { await second.shutdown() } }
        #expect(try await action(second, user: me) == .deny)
        #expect(await second.configuration.activeProfileState(for: me).source == .focus)
        let again = second.connectAgent()
        #expect(try await set(FocusChoice(), at: start - 1, second, again).choice.profileID == "work", "late is late after a restart too")
        _ = try await set(FocusChoice(), at: start + 0.001, second, again)
        #expect(await second.configuration.activeProfileState(for: me).profileID == nil)
    }

    @Test("a person who may not switch profiles still holds questions, and a deleted profile is dropped")
    func whatIsNotAllowed() async throws {
        let h = try await ServiceHarness.make(profiles: [work], writers: [me &+ 1])
        defer { Task { await h.shutdown() } }
        try await setSettings(h, #""security":{"allowProfileSwitching":false}"#)
        let agent = h.connectAgent()
        let start = now
        let status = try await set(FocusChoice(profileID: "work", holdsQuestions: true), at: start, h, agent)
        #expect(status.choice == FocusChoice(holdsQuestions: true))
        #expect(await h.configuration.activeProfileState().profileID == nil)
        try await setSettings(h, #""security":{"allowProfileSwitching":true}"#)
        #expect(try await set(FocusChoice(profileID: "gone"), at: start + 0.001, h, agent).choice == FocusChoice())
        _ = try await set(FocusChoice(profileID: "work"), at: start + 0.002, h, agent)
        let revision = await h.configuration.revisions().revision
        _ = try await h.configuration.apply(ConfigurationChange(expectedRevision: revision, operations: [.deleteProfile(id: "work")]))
        #expect(await h.configuration.activeProfileState(for: me).profileID == nil)
        #expect(await h.configuration.focusStatus(of: me).choice == FocusChoice())
    }

    @Test("a program other than the app cannot say what the Focus is")
    func onlyTheApp() async throws {
        let h = try await ServiceHarness.make(origin: .terminal)
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent()
        await expectFailure(.unauthorized) { _ = try await set(FocusChoice(holdsQuestions: true), at: now, h, agent) }
        await expectFailure(.unauthorized) { _ = try await h.agentCall(agent) { $0.takeHeldQuestions?(withReply: $1) } }
    }
}
