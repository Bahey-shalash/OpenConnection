import XCTest
import Foundation
import Darwin
import PolicyCore
import PolicyService
import ProcessIdentityBoundary
import CryptoKit
import TrafficStats
@testable import FilterPlatform
import PolicyWire

final class XPCDecisionBridgeTests: XCTestCase {
    private struct Fixture {
        let token: Data
        let principal: AgentPrincipal
        let pin: PeerCodePin
        let coordinator: PolicyCoordinator
        let listener: AuthenticatedProviderListener
        let bridge: XPCDecisionBridge
    }
    private func fixture(policy: Policy = Policy(rules: []), timeout: TimeInterval = 1, traffic: TrafficStatsHub? = nil) throws -> Fixture {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let identity = try AuditProcessIdentity.resolveTrustedAuditToken(token)
        let pin = try PeerCodePin.codeDirectoryHash(XCTUnwrap(identity.codeDirectoryHash))
        let coordinator = try PolicyCoordinator(policy: policy, observer: traffic)
        let listener = AuthenticatedProviderListener(listener: .anonymous(), pin: pin, coordinator: coordinator, traffic: traffic)
        listener.activate()
        let bridge = try XPCDecisionBridge(
            endpoint: listener.listener.endpoint, daemonPin: pin, handshakeDuration: 1, pollInterval: 0.02, udpDuration: timeout, tcpDuration: timeout)
        let principal = AgentPrincipal(userID: identity.subject.effectiveUserID, sessionID: "audit-session:\(identity.subject.auditSessionID)")
        return Fixture(token: token, principal: principal, pin: pin, coordinator: coordinator, listener: listener, bridge: bridge)
    }
    private func start(_ bridge: XPCDecisionBridge) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            bridge.start { error in if let error { continuation.resume(throwing: error) } else { continuation.resume() } }
        }
    }
    private func flow(
        _ token: Data, id: UUID = UUID(), direction: CapturedFlow.Direction = .outgoing, host: String = "192.0.2.7", family: Int32 = AF_INET,
        processToken: Data? = nil
    ) -> CapturedFlow {
        CapturedFlow(
            id: id, sourceAppAuditToken: token, sourceProcessAuditToken: processToken ?? token, direction: direction, transport: .tcp, socketFamily: family,
            socketType: SOCK_STREAM, socketProtocol: IPPROTO_TCP, remote: CapturedEndpoint(host: host, port: 443), assertedHostname: "asserted-only.example",
            observedAt: testObservedAt)
    }
    private func decide(_ bridge: XPCDecisionBridge, _ flow: CapturedFlow) async -> BridgeVerdict {
        await withCheckedContinuation { continuation in bridge.decide(flow) { continuation.resume(returning: $0) } }
    }
    /// The service's own coordinator is the event to wait for: yield until the in-process listener has admitted the flow.
    private func waitForPrompt(_ fixture: Fixture) async throws -> Prompt {
        var found: Prompt?
        await until("the service opens a prompt") {
            found = await fixture.coordinator.outstandingPrompts(for: fixture.principal).first
            return found != nil
        }
        return try XCTUnwrap(found)
    }
    private func waitUntilPromptsGone(_ fixture: Fixture) async throws {
        await until("the cancelled prompt is retired") { await fixture.coordinator.outstandingPrompts(for: fixture.principal).isEmpty }
    }
    func testRealPinnedProviderHandshakeAndAllowedRule() async throws {
        let f = try fixture(policy: Policy(rules: [Rule(id: "allow", action: .allow)]))
        defer {
            f.bridge.stop()
            f.listener.invalidate()
        }
        try await start(f.bridge)
        let result = await decide(f.bridge, flow(f.token))
        XCTAssertEqual(result, .allow)
    }
    private func icmpFlow(_ token: Data, protocol number: Int32 = IPPROTO_ICMP) -> CapturedFlow {
        CapturedFlow(
            id: UUID(), sourceAppAuditToken: token, sourceProcessAuditToken: token, direction: .outgoing, transport: .icmp, socketFamily: AF_INET,
            socketType: SOCK_DGRAM, socketProtocol: number, remote: CapturedEndpoint(host: "192.0.2.7", port: 0), observedAt: testObservedAt)
    }
    func testICMPFlowsBecomePortlessProviderClaims() throws {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let icmp = try XCTUnwrap(XPCDecisionBridge.envelope(icmpFlow(token)))
        XCTAssertEqual(icmp.transport, .icmp)
        XCTAssertNil(icmp.remotePort)
        XCTAssertNil(XPCDecisionBridge.envelope(icmpFlow(token, protocol: IPPROTO_TCP)), "a flow labelled ICMP must carry an ICMP protocol number")
        let other = CapturedFlow(
            id: UUID(), sourceAppAuditToken: token, sourceProcessAuditToken: token, direction: .outgoing, transport: .other, socketFamily: AF_INET,
            socketType: SOCK_RAW, socketProtocol: 132, remote: CapturedEndpoint(host: "192.0.2.7", port: 0), observedAt: testObservedAt)
        XCTAssertEqual(try XCTUnwrap(XPCDecisionBridge.envelope(other)).transport, .other)
    }
    func testSilentAllowLetsICMPThroughInsteadOfDenyingIt() async throws {
        // Regression: the filter used to deny every non-TCP/UDP flow before asking the policy, which broke ping in Silent Allow.
        let f = try fixture(policy: Policy(rules: [], mode: .silentAllow))
        defer {
            f.bridge.stop()
            f.listener.invalidate()
        }
        try await start(f.bridge)
        let result = await decide(f.bridge, icmpFlow(f.token))
        XCTAssertEqual(result, .allow)
    }
    func testPendingProviderPollTracksAuthenticatedUserResponseAndUnverifiedName() async throws {
        let f = try fixture()
        defer {
            f.bridge.stop()
            f.listener.invalidate()
        }
        try await start(f.bridge)
        let input = flow(f.token)
        let pendingDecision = Task { await self.decide(f.bridge, input) }
        let prompt = try await waitForPrompt(f)
        XCTAssertEqual(prompt.flow.assertedHostname, "asserted-only.example")
        XCTAssertNil(prompt.flow.verifiedHostnames)
        _ = try await f.coordinator.respond(token: prompt.token, action: .allow, principal: f.principal)
        let result = await pendingDecision.value
        XCTAssertEqual(result, .allow)
    }
    func testTimeoutDeniesAndRetiresProviderPrompt() async throws {
        let f = try fixture(timeout: 0.1)
        defer {
            f.bridge.stop()
            f.listener.invalidate()
        }
        try await start(f.bridge)
        let result = await decide(f.bridge, flow(f.token))
        XCTAssertEqual(result, .deny)
        try await waitUntilPromptsGone(f)
    }
    func testCancelSuppressesDecisionAndCleansLateAdmission() async throws {
        let f = try fixture()
        defer {
            f.bridge.stop()
            f.listener.invalidate()
        }
        try await start(f.bridge)
        let input = flow(f.token)
        let response = expectation(description: "Canceled request must not complete")
        response.isInverted = true
        f.bridge.decide(input) { _ in response.fulfill() }
        f.bridge.cancel(flowID: input.id)
        await fulfillment(of: [response], timeout: 0.2)
        try await waitUntilPromptsGone(f)
    }
    func testMalformedOSFactsNeverBecomeProviderClaims() async throws {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        XCTAssertNil(XPCDecisionBridge.envelope(flow(token, direction: .unknown)))
        XCTAssertNil(XPCDecisionBridge.envelope(flow(token, host: "host.example")))
        XCTAssertNil(XPCDecisionBridge.envelope(flow(token, host: "192.0.2.7", family: AF_INET6)))
        XCTAssertNil(XPCDecisionBridge.envelope(flow(Data([1, 2, 3]))))
        let missingProcess = CapturedFlow(
            id: UUID(), sourceAppAuditToken: token, sourceProcessAuditToken: nil, direction: .outgoing, transport: .tcp, socketFamily: AF_INET,
            socketType: SOCK_STREAM, socketProtocol: IPPROTO_TCP, remote: CapturedEndpoint(host: "192.0.2.7", port: 443), observedAt: testObservedAt)
        XCTAssertNil(XPCDecisionBridge.envelope(missingProcess))
        let valid = try XCTUnwrap(XPCDecisionBridge.envelope(flow(token)))
        XCTAssertEqual(valid.sourceAppAuditToken, token)
        XCTAssertEqual(valid.sourceProcessAuditToken, token)
        XCTAssertEqual(valid.assertedHostname, "asserted-only.example")
    }
    func testWrongServerCodePinCannotCompleteReadyHandshake() async throws {
        let f = try fixture()
        defer {
            f.bridge.stop()
            f.listener.invalidate()
        }
        let incorrect = try XPCDecisionBridge(
            endpoint: f.listener.listener.endpoint, daemonPin: .codeDirectoryHash(Data(repeating: 0, count: 20)), handshakeDuration: 0.5)
        defer { incorrect.stop() }
        do {
            try await start(incorrect)
            XCTFail("Wrong daemon code identity accepted")
        } catch {}
    }
    func testWrongProviderCodePinIsRejectedByListener() async throws {
        let f = try fixture()
        defer {
            f.bridge.stop()
            f.listener.invalidate()
        }
        let rejecting = AuthenticatedProviderListener(
            listener: .anonymous(), pin: try .codeDirectoryHash(Data(repeating: 0, count: 20)), coordinator: f.coordinator)
        rejecting.activate()
        defer { rejecting.invalidate() }
        let client = try XPCDecisionBridge(endpoint: rejecting.listener.endpoint, daemonPin: f.pin, handshakeDuration: 0.5)
        defer { client.stop() }
        do {
            try await start(client)
            XCTFail("Server accepted wrong provider code identity")
        } catch {}
    }
    func testStopFailsOpenForPendingAndClosesDaemonFlowOwner() async throws {
        // Fail-open (27 October 2026): a flow the service can no longer decide is allowed, not denied.
        let f = try fixture()
        defer { f.listener.invalidate() }
        try await start(f.bridge)
        let pendingDecision = Task { await self.decide(f.bridge, self.flow(f.token)) }
        _ = try await waitForPrompt(f)
        f.bridge.stop()
        let result = await pendingDecision.value
        XCTAssertEqual(result, .allow)
        try await waitUntilPromptsGone(f)
    }
    func testDecidedReplyMustBindFlowAndExcludeAsk() throws {
        let id = UUID()
        func data(_ flowID: UUID, action: String, state: String = "decided") throws -> Data {
            try JSONSerialization.data(withJSONObject: [
                "state": state, "decision": ["flowID": flowID.uuidString, "action": action, "reason": "test", "hideFromMonitor": false]
            ])
        }
        XCTAssertThrowsError(try XPCDecisionBridge.interpret(data(UUID(), action: "allow"), flowID: id))
        XCTAssertThrowsError(try XPCDecisionBridge.interpret(data(id, action: "ask"), flowID: id))
        XCTAssertThrowsError(try XPCDecisionBridge.interpret(data(id, action: "allow", state: "pending"), flowID: id))
        guard case .decided(let result) = try XPCDecisionBridge.interpret(data(id, action: "allow"), flowID: id) else { return XCTFail() }
        XCTAssertEqual(result, .allow)
    }
    func testActualProviderTransportForwardsSuppliedCountersAndClosesHistory() async throws {
        // Synthetic observations exercise transport; no claim of an activated NE report is made.
        let history = try statistics()
        let f = try fixture(policy: Policy(rules: [Rule(id: "allow", action: .allow)]), traffic: history)
        defer {
            f.bridge.stop()
            f.listener.invalidate()
        }
        try await start(f.bridge)
        let input = flow(f.token)
        let result = await decide(f.bridge, input)
        XCTAssertEqual(result, .allow)
        f.bridge.report(flowID: input.id, disposition: .allow, sent: 100, received: 200, closed: false, observedAt: testObservedAt)
        // Must not regress accepted cumulative state.
        f.bridge.report(flowID: input.id, disposition: .allow, sent: 50, received: 50, closed: false, observedAt: testObservedAt)
        f.bridge.report(flowID: input.id, disposition: .allow, sent: 300, received: 400, closed: true, observedAt: testObservedAt)
        let entry = try await waitForClosedEntry(history, viewer: f.principal.userID)
        XCTAssertEqual(entry.latest?.closed, true)
        let snapshot = try await history.historySnapshot(userID: f.principal.userID)
        XCTAssertEqual(snapshot.totalTraffic.sent, 300)
        XCTAssertEqual(snapshot.totalTraffic.received, 400)
        XCTAssertEqual(snapshot.connections.first?.descriptor.historicalVerdict, .allowed)
        XCTAssertTrue(snapshot.connections.first?.descriptor.verifiedHostnames.isEmpty == true)
    }
    /// A dropped flow gets no statistics or close report from the OS; the provider reports the denial itself as a closed,
    /// empty flow. Regression for the VM test where denied connections never appeared in the history.
    func testDeniedFlowsReachTheHistoryWithTheirRule() async throws {
        let history = try statistics()
        let f = try fixture(policy: Policy(rules: [Rule(id: "deny-test", action: .deny)]), traffic: history)
        defer {
            f.bridge.stop()
            f.listener.invalidate()
        }
        try await start(f.bridge)
        let input = flow(f.token)
        let result = await decide(f.bridge, input)
        XCTAssertEqual(result, .deny)
        f.bridge.report(flowID: input.id, disposition: .deny, sent: 0, received: 0, closed: true, observedAt: testObservedAt)
        let entry = try await waitForClosedEntry(history, viewer: f.principal.userID)
        XCTAssertEqual(entry.descriptor.historicalVerdict, .denied)
        XCTAssertEqual(entry.descriptor.historicalRuleID, "deny-test")
    }
    func testAnUnansweredAlertsDenialReachesTheHistory() async throws {
        let history = try statistics()
        let f = try fixture(timeout: 0.3, traffic: history)
        defer {
            f.bridge.stop()
            f.listener.invalidate()
        }
        try await start(f.bridge)
        let input = flow(f.token)
        let result = await decide(f.bridge, input)
        XCTAssertEqual(result, .deny)
        // The bridge reports this denial itself; the provider's own report that follows is a no-op.
        f.bridge.report(flowID: input.id, disposition: .deny, sent: 0, received: 0, closed: true, observedAt: testObservedAt)
        let entry = try await waitForClosedEntry(history, viewer: f.principal.userID)
        XCTAssertEqual(entry.descriptor.historicalVerdict, .denied)
        XCTAssertNil(entry.descriptor.historicalRuleID)
        let connections = try await history.historySnapshot(userID: f.principal.userID).connections
        XCTAssertEqual(connections.count, 1)
    }
    /// The statistics store that answers the history, in a directory removed when the test ends.
    private func statistics() throws -> TrafficStatsHub {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("oc-bridge-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return try TrafficStatsHub(directory: directory, key: SymmetricKey(data: Data(repeating: 7, count: 32)), durable: false)
    }
    private func waitForClosedEntry(_ history: TrafficStatsHub, viewer: UInt32) async throws -> ConnectionRecord {
        var found: ConnectionRecord?
        await until("the closed flow reaches the history") {
            found = try? await history.historySnapshot(userID: viewer).connections.first.flatMap { $0.latest?.closed == true ? $0 : nil }
            return found != nil
        }
        return try XCTUnwrap(found)
    }
    func testStoppedBridgeFailsOpenWithoutRPC() async throws {
        let f = try fixture()
        defer { f.listener.invalidate() }
        try await start(f.bridge)
        f.bridge.stop()
        let result = await decide(f.bridge, flow(f.token))
        XCTAssertEqual(result, .allow, "a stopped bridge must never block the machine's connections")
    }
    func testServiceDisappearingAllowsPendingReportsFailureAndKeepsAllowing() async throws {
        // Regression for the live outage: the daemon went away while the filter ran, and every connection was denied.
        let f = try fixture()
        try await start(f.bridge)
        let failed = expectation(description: "the provider is told the service is gone")
        f.bridge.setFailureHandler { _ in failed.fulfill() }
        let pendingDecision = Task { await self.decide(f.bridge, self.flow(f.token)) }
        _ = try await waitForPrompt(f)
        f.listener.invalidate()  // the service disappears
        let result = await pendingDecision.value
        XCTAssertEqual(result, .allow)
        await fulfillment(of: [failed], timeout: 2)
        let later = await decide(f.bridge, flow(f.token))
        XCTAssertEqual(later, .allow)
    }
    func testAnOpenAlertThatNobodyAnswersIsStillDenied() async throws {
        // The one timeout that blocks: the service said "pending" (an alert is open) and nobody answered in time.
        let f = try fixture(timeout: 0.3)
        defer {
            f.bridge.stop()
            f.listener.invalidate()
        }
        try await start(f.bridge)
        let result = await decide(f.bridge, flow(f.token))
        XCTAssertEqual(result, .deny)
    }
}
