import Foundation
import PolicyCore
import PolicyWire
import ProcessIdentityBoundary
import SharedTestSupport
import Testing

@testable import PolicyService

/// Change pushes to a subscribed agent connection over real code-pinned anonymous XPC.
@Suite(.tags(.integration))
struct ServiceChangeHubIntegrationTests {
    @Test("changes are pushed to the subscribed connection and coalesced")
    func changesArePushedToTheSubscribedConnectionAndCoalesced() async throws {
        let profile = Profile(id: "work", name: "Work", mode: .silentDeny)
        let h = try await ServiceHarness.make(profiles: [profile])
        defer { Task { await h.shutdown() } }
        let recorder = ChangeRecorder()
        let agent = h.connectAgent(receiver: recorder)
        let plain = h.connectAgent()  // a client that never subscribed
        // Nothing is pushed before subscribing.
        _ = try await h.agentCall(agent) { $0.configurationRevisions(withReply: $1) }
        #expect(recorder.received.isEmpty)
        let initial = try await h.agentDecode(ChangeNotification.self, agent) { $0.subscribeToChanges(withReply: $1) }
        #expect(initial.sequence == 0)
        #expect(initial.state?.revisions == ConfigurationRevisions(revision: 1, settingsRevision: 0))
        #expect(initial.state?.pendingPromptCount == 0)
        #expect(h.changes.subscriberCount == 1)

        // Configuration.
        var change = try WireCoding.encoder.encode(
            ConfigurationChange(expectedRevision: 1, operations: [.upsertRule(Rule(id: "r1", action: .allow, destination: Destination(.ip, "192.0.2.7")))]))
        _ = try await h.agentCall(agent) { $0.updateConfiguration(payload: change, withReply: $1) }
        var seen = await recorder.waitFor { $0.contains(.configuration) }
        #expect(seen)
        #expect(recorder.received.last?.state?.revisions.revision == 2)
        // Settings.
        recorder.clear()
        let settings = try WireCoding.encoder.encode(SettingsChange(expectedRevision: 0, data: Data(#"{"x":1}"#.utf8)))
        _ = try await h.agentCall(agent) { $0.updateSettings(payload: settings, withReply: $1) }
        seen = await recorder.waitFor { $0.contains(.settings) }
        #expect(seen)
        #expect(recorder.received.last?.state?.revisions.settingsRevision == 1)
        // Active profile.
        recorder.clear()
        let switchProfile = try WireCoding.encoder.encode(ActiveProfileChange(profileID: "work"))
        _ = try await h.agentCall(plain) { $0.setActiveProfile(payload: switchProfile, withReply: $1) }  // done by another connection
        seen = await recorder.waitFor { $0.contains(.activeProfile) }
        #expect(seen)
        #expect(recorder.received.last?.state?.activeProfileID == "work")
        // A prompt appears and is answered: the count in the pushed state follows.
        recorder.clear()
        change = try WireCoding.encoder.encode(
            ConfigurationChange(expectedRevision: 2, operations: [.setOperationMode(.interactive), .setActiveProfile(nil)]))
        _ = try await h.agentCall(agent) { $0.updateConfiguration(payload: change, withReply: $1) }
        let provider = h.connectProvider()
        let flow = try await h.admit(provider, address: "198.51.100.77")
        #expect(flow.evaluation.state == .pending)
        seen = await recorder.waitFor { $0.received.contains { $0.kinds.contains(.prompts) && $0.state?.pendingPromptCount == 1 } }
        #expect(seen)
        recorder.clear()
        let prompt = try await h.prompts(agent).first!
        _ = try await h.agentCall(agent) { $0.respond(token: prompt.token.uuidString, action: "allow", withReply: $1) }
        seen = await recorder.waitFor { $0.received.contains { $0.kinds.contains(.prompts) && $0.state?.pendingPromptCount == 0 } }
        #expect(seen)
        // Sequence numbers only go up.
        let numbers = recorder.received.map(\.sequence)
        #expect(numbers == numbers.sorted())
        #expect(!(numbers.contains(0)))

        // Coalescing: many changes in a row do not produce one notification each.
        recorder.clear()
        for _ in 0..<50 { h.changes.publish(.configuration) }
        await h.changes.flush()
        let burst = await recorder.waitFor { $0.contains(.configuration) }
        #expect(burst)
        #expect(recorder.received.count < 50)
        // The first push of the burst is not the last: wait for the last one the hub sent, so none is still in flight at the unsubscribe.
        let lastSequence = h.changes.lastSequence
        let drained = await recorder.waitFor { $0.received.last?.sequence == lastSequence }
        #expect(drained, "every push of the burst has arrived")
        // Unsubscribing stops the pushes.
        let removed = try await h.agentCall(agent) { proxy, reply in proxy.unsubscribeFromChanges { reply(Data([$0 ? 1 : 0]), nil) } }
        #expect(removed == Data([1]))
        #expect(h.changes.subscriberCount == 0)
        recorder.clear()
        h.changes.publish(.settings)
        await h.changes.flush()
        try await h.barrier(agent)
        #expect(recorder.received.isEmpty)
        // A dropped connection is forgotten.
        _ = try await h.agentCall(agent) { $0.subscribeToChanges(withReply: $1) }
        #expect(h.changes.subscriberCount == 1)
        agent.invalidate()
        let gone = await waitForTeardown { h.changes.subscriberCount == 0 }
        #expect(gone)
        await h.shutdown()
    }

    @Test("subscribing without a hub is unavailable")
    func subscribingWithoutAHubIsUnavailable() async throws {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let pin = try PeerCodePin.codeDirectoryHash(#require(AuditProcessIdentity.resolveTrustedAuditToken(token).codeDirectoryHash))
        let coordinator = try PolicyCoordinator(policy: Policy(rules: []))
        let server = AuthenticatedAgentListener(listener: NSXPCListener.anonymous(), pin: pin, coordinator: coordinator, writers: .listed([]))
        server.activate()
        defer { server.invalidate() }
        let connection = NSXPCConnection(listenerEndpoint: server.listener.endpoint)
        connection.setCodeSigningRequirement(pin.requirement)
        connection.remoteObjectInterface = NSXPCInterface(with: AgentRPC.self)
        connection.resume()
        defer { connection.invalidate() }
        let reply = await agentReply(connection) { $0.subscribeToChanges(withReply: $1) }
        #expect(reply?.data == nil)
        #expect(reply?.error.map(ServiceReplyError.init(wire:)) == .unavailable)
    }

    /// A subscribe call may still wait for the settings when its connection ends.
    @Test("a subscribe that finishes after its connection ended leaves no subscriber")
    func aSubscribeAfterTheEndLeavesNoSubscriber() {
        let changes = ServiceChangeHub()
        let dns = DNSTelemetryHub()
        let connection = NSXPCConnection(serviceName: "ended")
        defer { connection.invalidate() }
        let pushes = AgentPushSubscriptions(connection: connection, changes: changes, dns: dns)
        let principal = AgentPrincipal(userID: 501, sessionID: "s")
        pushes.unsubscribeAll()
        pushes.subscribeToChanges(on: changes, principal: principal)
        pushes.subscribeToDNS(on: dns, principal: principal, interest: DNSSubscription(), othersAllowed: false, systemAccounts: false)
        #expect(changes.subscriberCount == 0)
        #expect(dns.subscriberCount == 0)
        #expect(!dns.loggingActive, "nobody looks at the DNS log")
    }
}
