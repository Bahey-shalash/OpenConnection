import XCTest
import Foundation
import PolicyCore
import ProcessIdentityBoundary
@testable import PolicyService
import PolicyWire

/// Cancel for prompts of ended processes, and the change push, over real code-pinned anonymous XPC.
final class CancelAndPushTests: XCTestCase, @unchecked Sendable {
    private func expectFailure(_ expected: ServiceReplyError, _ body: () async throws -> Void, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            try await body()
            XCTFail("Expected \(expected)", file: file, line: line)
        } catch let error as ServiceReplyError { XCTAssertEqual(error, expected, file: file, line: line) } catch {
            XCTFail("Unexpected \(error)", file: file, line: line)
        }
    }
    private func cancel(_ h: ServiceHarness, _ agent: NSXPCConnection, _ token: UUID, others: Bool = false) async throws -> PromptCancelResult {
        let payload = try WireCoding.encoder.encode(PromptCancelRequest(token: token, includeOtherTerminatedOfSameExecutable: others))
        return try await h.agentDecode(PromptCancelResult.self, agent) { $0.cancelPrompt(payload: payload, withReply: $1) }
    }

    func testCancelOnlyWorksForEndedProcessesAndCancelAllIsLimitedToTheSameExecutable() async throws {
        let live = ScriptedLiveness(["pA": false, "pA2": false, "pB": true, "pC": false])
        let h = try await ServiceHarness.make(liveness: live)
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent()
        // Four prompts of three executables. /bin/a: instances pA and pA2 ended; /bin/b: pB still runs; /bin/c: pC ended.
        for (id, path, instance) in [("a1", "/bin/a", "pA"), ("a2", "/bin/a", "pA"), ("a3", "/bin/a", "pA2"), ("b1", "/bin/b", "pB"), ("c1", "/bin/c", "pC")] {
            guard case .pending = try await h.coordinator.evaluate(h.manualFlow(id, path: path, instance: instance), principal: h.principal) else {
                return XCTFail("Expected prompt")
            }
        }
        let prompts = try await h.prompts(agent)
        func token(_ id: String) throws -> UUID { try XCTUnwrap(prompts.first { $0.flow.id == id }).token }
        // The service reports which processes have ended; the client never says so.
        XCTAssertEqual(
            Dictionary(uniqueKeysWithValues: prompts.map { ($0.flow.id, $0.processEnded) }), ["a1": true, "a2": true, "a3": true, "b1": false, "c1": true])
        // A running process cannot be cancelled.
        await expectFailure(.invalid("process-running")) { _ = try await self.cancel(h, agent, try token("b1")) }
        // One prompt: only that one goes.
        let single = try await cancel(h, agent, try token("a1"))
        XCTAssertEqual(single.cancelled, [try token("a1")])
        let decided = await h.coordinator.decision(for: "a1")
        XCTAssertEqual(decided?.action, .deny)
        XCTAssertEqual(decided?.reason, "Cancelled: the process ended")
        XCTAssertNil(decided?.ruleID)
        // A second cancel of the same prompt is stale.
        await expectFailure(.stalePrompt) { _ = try await self.cancel(h, agent, try token("a1")) }
        // "Cancel all" of a2: the other ended attempts of /bin/a (a3, from another dead instance), not b1 (running) and not c1 (other executable).
        let group = try await cancel(h, agent, try token("a2"), others: true)
        XCTAssertEqual(Set(group.cancelled), [try token("a2"), try token("a3")])
        let remaining = try await h.prompts(agent)
        XCTAssertEqual(Set(remaining.map(\.flow.id)), ["b1", "c1"])
        // Every ended prompt of the caller at once.
        let all = try await h.agentDecode(PromptCancelResult.self, agent) { $0.cancelTerminatedPrompts(withReply: $1) }
        XCTAssertEqual(all.cancelled, [try token("c1")])
        let last = try await h.prompts(agent)
        XCTAssertEqual(last.map(\.flow.id), ["b1"])
        // The process ends later: now it can be cancelled.
        live.set("pB", alive: false)
        let nowEnded = try await h.prompts(agent)
        XCTAssertEqual(nowEnded.first?.processEnded, true)
        let done = try await h.agentDecode(PromptCancelResult.self, agent) { $0.cancelTerminatedPrompts(withReply: $1) }
        XCTAssertEqual(done.cancelled.count, 1)
        // A cancelled prompt never reaches the monitor as traffic.
        let rows = try await h.hub.connections(userID: geteuid(), TrafficConnectionsQuery())
        XCTAssertTrue(rows.isEmpty, "cancelled flows are neither allowed nor denied traffic")
        await h.shutdown()
    }

    func testAnotherUsersPromptCannotBeCancelledAndTheTickerNoticesEndedProcesses() async throws {
        let live = ScriptedLiveness(["p1": false])
        let h = try await ServiceHarness.make(liveness: live)
        defer { Task { await h.shutdown() } }
        guard case .pending(let prompt) = try await h.coordinator.evaluate(h.manualFlow("f1", path: "/bin/a", instance: "p1"), principal: h.principal) else {
            return XCTFail("Expected prompt")
        }
        let stranger = AgentPrincipal(userID: geteuid() &+ 1, sessionID: "audit-session:9")
        do {
            _ = try await h.coordinator.cancelPrompt(token: prompt.token, principal: stranger)
            XCTFail("Cancelled another user's prompt")
        } catch ServiceError.unauthorized {}
        do {
            let none = try await h.coordinator.cancelTerminatedPrompts(principal: stranger)
            XCTAssertTrue(none.isEmpty)
        }
        // Without any RPC a sweep (the ticker's job) finds the ended process and announces a prompt change.
        let recorder = ChangeRecorder()
        let connection = h.connectAgent(receiver: recorder)
        _ = try await h.agentCall(connection) { $0.subscribeToChanges(withReply: $1) }
        let found = await h.coordinator.refreshProcessLiveness()
        XCTAssertEqual(found, 1)
        let announced = await recorder.waitFor { $0.contains(.prompts) }
        XCTAssertTrue(announced)
        let again = await h.coordinator.refreshProcessLiveness()
        XCTAssertEqual(again, 0, "an ended process is reported once")
        await h.shutdown()
    }

    /// End to end on the live code-signing adapter: this process, and a child that has really exited.
    func testAuditTokenLivenessSeesOwnProcessAndAnEndedOne() throws {
        let checker = AuditTokenLiveness(codeSigning: SecurityCodeSigning.shared)
        let own = try AuditProcessIdentity.currentProcessAuditToken()
        XCTAssertEqual(checker.isAlive(instanceID: "audit-token:" + own.base64EncodedString()), true)
        // A child that has exited: same token layout, its pid and pid version. The kernel no longer resolves it.
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try child.run()
        child.waitUntilExit()
        var words = [UInt32](repeating: 0, count: 8)
        _ = words.withUnsafeMutableBytes { own.copyBytes(to: $0) }
        words[5] = UInt32(child.processIdentifier)
        words[7] = 1
        let ended = Data(bytes: words, count: 32)
        XCTAssertEqual(checker.isAlive(instanceID: "audit-token:" + ended.base64EncodedString()), false)
        // The same pid with this process's pid version is not alive either: no pid-only matching.
        var reused = [UInt32](repeating: 0, count: 8)
        _ = reused.withUnsafeMutableBytes { own.copyBytes(to: $0) }
        reused[7] = reused[7] &+ 17
        XCTAssertEqual(checker.isAlive(instanceID: "audit-token:" + Data(bytes: reused, count: 32).base64EncodedString()), false)
        // Unusable identities are unknown, never "ended".
        XCTAssertNil(checker.isAlive(instanceID: "pid-1234"))
        XCTAssertNil(checker.isAlive(instanceID: "audit-token:not-base64!"))
        XCTAssertNil(checker.isAlive(instanceID: "audit-token:" + Data(count: 5).base64EncodedString()))
    }

    func testChangesArePushedToTheSubscribedConnectionAndCoalesced() async throws {
        let profile = Profile(id: "work", name: "Work", mode: .silentDeny)
        let h = try await ServiceHarness.make(profiles: [profile])
        defer { Task { await h.shutdown() } }
        let recorder = ChangeRecorder()
        let agent = h.connectAgent(receiver: recorder)
        let plain = h.connectAgent()  // a client that never subscribed
        // Nothing is pushed before subscribing.
        _ = try await h.agentCall(agent) { $0.configurationRevisions(withReply: $1) }
        XCTAssertTrue(recorder.received.isEmpty)
        let initial = try await h.agentDecode(ChangeNotification.self, agent) { $0.subscribeToChanges(withReply: $1) }
        XCTAssertEqual(initial.sequence, 0)
        XCTAssertEqual(initial.state?.revisions, ConfigurationRevisions(revision: 1, settingsRevision: 0))
        XCTAssertEqual(initial.state?.pendingPromptCount, 0)
        XCTAssertEqual(h.changes.subscriberCount, 1)

        // Configuration.
        var change = try WireCoding.encoder.encode(
            ConfigurationChange(expectedRevision: 1, operations: [.upsertRule(Rule(id: "r1", action: .allow, destination: Destination(.ip, "192.0.2.7")))]))
        _ = try await h.agentCall(agent) { $0.updateConfiguration(payload: change, withReply: $1) }
        var seen = await recorder.waitFor { $0.contains(.configuration) }
        XCTAssertTrue(seen)
        XCTAssertEqual(recorder.received.last?.state?.revisions.revision, 2)
        // Settings.
        recorder.clear()
        let settings = try WireCoding.encoder.encode(SettingsChange(expectedRevision: 0, data: Data(#"{"x":1}"#.utf8)))
        _ = try await h.agentCall(agent) { $0.updateSettings(payload: settings, withReply: $1) }
        seen = await recorder.waitFor { $0.contains(.settings) }
        XCTAssertTrue(seen)
        XCTAssertEqual(recorder.received.last?.state?.revisions.settingsRevision, 1)
        // Active profile.
        recorder.clear()
        let switchProfile = try WireCoding.encoder.encode(ActiveProfileChange(profileID: "work"))
        _ = try await h.agentCall(plain) { $0.setActiveProfile(payload: switchProfile, withReply: $1) }  // done by another connection
        seen = await recorder.waitFor { $0.contains(.activeProfile) }
        XCTAssertTrue(seen)
        XCTAssertEqual(recorder.received.last?.state?.activeProfileID, "work")
        // A prompt appears and is answered: the count in the pushed state follows.
        recorder.clear()
        change = try WireCoding.encoder.encode(
            ConfigurationChange(expectedRevision: 2, operations: [.setOperationMode(.interactive), .setActiveProfile(nil)]))
        _ = try await h.agentCall(agent) { $0.updateConfiguration(payload: change, withReply: $1) }
        let provider = h.connectProvider()
        let flow = try await h.admit(provider, address: "198.51.100.77")
        XCTAssertEqual(flow.evaluation.state, .pending)
        seen = await recorder.waitFor { $0.received.contains { $0.kinds.contains(.prompts) && $0.state?.pendingPromptCount == 1 } }
        XCTAssertTrue(seen)
        recorder.clear()
        let prompt = try await h.prompts(agent).first!
        _ = try await h.agentCall(agent) { $0.respond(token: prompt.token.uuidString, action: "allow", withReply: $1) }
        seen = await recorder.waitFor { $0.received.contains { $0.kinds.contains(.prompts) && $0.state?.pendingPromptCount == 0 } }
        XCTAssertTrue(seen)
        // Sequence numbers only go up.
        let numbers = recorder.received.map(\.sequence)
        XCTAssertEqual(numbers, numbers.sorted())
        XCTAssertFalse(numbers.contains(0))

        // Coalescing: many changes in a row do not produce one notification each.
        recorder.clear()
        for _ in 0..<50 { h.changes.publish(.configuration) }
        await h.changes.flush()
        let burst = await recorder.waitFor { $0.contains(.configuration) }
        XCTAssertTrue(burst)
        XCTAssertLessThan(recorder.received.count, 50)
        // Unsubscribing stops the pushes.
        let removed = try await h.agentCall(agent) { proxy, reply in proxy.unsubscribeFromChanges { reply(Data([$0 ? 1 : 0]), nil) } }
        XCTAssertEqual(removed, Data([1]))
        XCTAssertEqual(h.changes.subscriberCount, 0)
        recorder.clear()
        h.changes.publish(.settings)
        await h.changes.flush()
        try await h.barrier(agent)
        XCTAssertTrue(recorder.received.isEmpty)
        // A dropped connection is forgotten.
        _ = try await h.agentCall(agent) { $0.subscribeToChanges(withReply: $1) }
        XCTAssertEqual(h.changes.subscriberCount, 1)
        agent.invalidate()
        let gone = await waitForTeardown { h.changes.subscriberCount == 0 }
        XCTAssertTrue(gone)
        await h.shutdown()
    }

    func testSubscribingWithoutAHubIsUnavailable() async throws {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let pin = try PeerCodePin.codeDirectoryHash(XCTUnwrap(AuditProcessIdentity.resolveTrustedAuditToken(token).codeDirectoryHash))
        let coordinator = try PolicyCoordinator(policy: Policy(rules: []))
        let server = AuthenticatedAgentListener(listener: NSXPCListener.anonymous(), pin: pin, coordinator: coordinator, writers: .listed([]))
        server.activate()
        defer { server.invalidate() }
        let connection = NSXPCConnection(listenerEndpoint: server.listener.endpoint)
        connection.setCodeSigningRequirement(pin.requirement)
        connection.remoteObjectInterface = NSXPCInterface(with: AgentRPC.self)
        connection.resume()
        defer { connection.invalidate() }
        let answered = expectation(description: "unavailable")
        let proxy = try XCTUnwrap(connection.remoteObjectProxyWithErrorHandler { _ in answered.fulfill() } as? AgentRPC)
        proxy.subscribeToChanges { data, error in
            XCTAssertNil(data)
            XCTAssertEqual(error.map(ServiceReplyError.init(wire:)), .unavailable)
            answered.fulfill()
        }
        await fulfillment(of: [answered], timeout: 5)
    }
}
