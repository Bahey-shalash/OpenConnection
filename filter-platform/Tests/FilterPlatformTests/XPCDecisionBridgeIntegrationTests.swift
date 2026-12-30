import Clocks
import CryptoKit
import Darwin
import Foundation
import PolicyCore
import PolicyService
import PolicyWire
import PortsTestSupport
import ProcessIdentityBoundary
import SharedTestSupport
import Testing
import TrafficStats

@testable import FilterPlatform

/// The decision bridge against a real, code-pinned provider listener of the service, and against a scripted one. It is an integration
/// suite because it needs the real machine: anonymous XPC listeners and connections, the process's own audit token and code signature,
/// and the service's real coordinator behind the listener.
///
/// The suite is `.serialized`: two of its tests install a log sink on the process-wide `ServiceLog`, and every test of it that builds a
/// flow without an envelope writes to that log. The decision tables of the bridge are in `XPCDecisionBridgeIntegrationTests+FailOpen`
/// and `XPCDecisionBridgeIntegrationTests+DenyModes`; the bridge's envelope and limit rules, which need no service, are in
/// `XPCDecisionBridgeTests`.
@Suite(.tags(.integration), .serialized)
struct XPCDecisionBridgeIntegrationTests {
    let token: Data
    let identity: ResolvedProcessIdentity
    let pin: PeerCodePin
    /// The statistics store directories of the tests that read the history, removed when the test ends.
    let scratch = ScratchFolder("bridge")

    init() throws {
        token = try AuditProcessIdentity.currentProcessAuditToken()
        identity = try AuditProcessIdentity.resolveTrustedAuditToken(token)
        pin = try PeerCodePin.codeDirectoryHash(try #require(identity.codeDirectoryHash))
    }

    struct Fixture {
        let token: Data
        let principal: AgentPrincipal
        let pin: PeerCodePin
        let coordinator: PolicyCoordinator
        let listener: AuthenticatedProviderListener
        let bridge: XPCDecisionBridge
    }
    func fixture(
        policy: Policy = Policy(rules: []), timeout: TimeInterval = 1, traffic: TrafficStatsHub? = nil, clock: any WallClock = SystemClock()
    ) throws -> Fixture {
        let coordinator = try PolicyCoordinator(policy: policy, observer: traffic)
        let listener = AuthenticatedProviderListener(listener: .anonymous(), pin: pin, coordinator: coordinator, traffic: traffic)
        listener.activate()
        let bridge = try XPCDecisionBridge(
            endpoint: listener.listener.endpoint, daemonPin: pin, handshakeDuration: 1, pollInterval: 0.02, udpDuration: timeout, tcpDuration: timeout,
            clock: clock)
        let principal = AgentPrincipal(userID: identity.subject.effectiveUserID, sessionID: "audit-session:\(identity.subject.auditSessionID)")
        return Fixture(token: token, principal: principal, pin: pin, coordinator: coordinator, listener: listener, bridge: bridge)
    }
    func start(_ bridge: XPCDecisionBridge) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            bridge.start { error in if let error { continuation.resume(throwing: error) } else { continuation.resume() } }
        }
    }
    func claimedFlow(
        _ token: Data, id: UUID = UUID(), direction: CapturedFlow.Direction = .outgoing, host: String = "192.0.2.7", family: Int32 = AF_INET,
        processToken: Data? = nil
    ) -> CapturedFlow {
        CapturedFlow(
            id: id, sourceAppAuditToken: token, sourceProcessAuditToken: processToken ?? token, direction: direction, transport: .tcp, socketFamily: family,
            socketType: SOCK_STREAM, socketProtocol: IPPROTO_TCP, remote: CapturedEndpoint(host: host, port: 443), assertedHostname: "asserted-only.example",
            observedAt: testObservedAt)
    }
    func decide(_ bridge: XPCDecisionBridge, _ flow: CapturedFlow) async -> BridgeVerdict {
        await withCheckedContinuation { continuation in bridge.decide(flow) { continuation.resume(returning: $0.verdict) } }
    }
    /// The service's own coordinator is the event to wait for: yield until the in-process listener has admitted the flow.
    private func waitForPrompt(_ fixture: Fixture) async throws -> Prompt {
        var found: Prompt?
        await until("the service opens a prompt") {
            found = await fixture.coordinator.outstandingPrompts(for: fixture.principal).first
            return found != nil
        }
        return try #require(found)
    }
    private func waitUntilPromptsGone(_ fixture: Fixture) async throws {
        await until("the cancelled prompt is retired") { await fixture.coordinator.outstandingPrompts(for: fixture.principal).isEmpty }
    }
    private func icmpFlow(_ token: Data, protocol number: Int32 = IPPROTO_ICMP) -> CapturedFlow {
        CapturedFlow(
            id: UUID(), sourceAppAuditToken: token, sourceProcessAuditToken: token, direction: .outgoing, transport: .icmp, socketFamily: AF_INET,
            socketType: SOCK_DGRAM, socketProtocol: number, remote: CapturedEndpoint(host: "192.0.2.7", port: 0), observedAt: testObservedAt)
    }

    // MARK: with the service's coordinator behind the listener

    @Test("a real pinned provider handshake decides by the allow rule")
    func realPinnedProviderHandshakeAndAllowedRule() async throws {
        let f = try fixture(policy: Policy(rules: [Rule(id: "allow", action: .allow)]))
        defer {
            f.bridge.stop()
            f.listener.invalidate()
        }
        try await start(f.bridge)
        let result = await decide(f.bridge, claimedFlow(f.token))
        #expect(result == .allow)
    }

    @Test("Silent Allow lets ICMP through instead of denying it")
    func silentAllowLetsICMPThroughInsteadOfDenyingIt() async throws {
        // Regression: the filter used to deny every non-TCP/UDP flow before asking the policy, which broke ping in Silent Allow.
        let f = try fixture(policy: Policy(rules: [], mode: .silentAllow))
        defer {
            f.bridge.stop()
            f.listener.invalidate()
        }
        try await start(f.bridge)
        let result = await decide(f.bridge, icmpFlow(f.token))
        #expect(result == .allow)
    }

    @Test("a pending provider poll follows the authenticated user's response and an unverified name")
    func pendingProviderPollTracksAuthenticatedUserResponseAndUnverifiedName() async throws {
        let f = try fixture()
        defer {
            f.bridge.stop()
            f.listener.invalidate()
        }
        try await start(f.bridge)
        let input = claimedFlow(f.token)
        let pendingDecision = Task { await self.decide(f.bridge, input) }
        let prompt = try await waitForPrompt(f)
        #expect(prompt.flow.assertedHostname == "asserted-only.example")
        #expect(prompt.flow.verifiedHostnames == nil)
        _ = try await f.coordinator.respond(token: prompt.token, action: .allow, principal: f.principal)
        let result = await pendingDecision.value
        #expect(result == .allow)
    }

    /// The deadline of an open alert, on a `ManualClock`: the service holds the alert open, and the clock reaches the deadline.
    @Test("a timeout denies and retires the provider prompt")
    func timeoutDeniesAndRetiresProviderPrompt() async throws {
        let clock = ManualClock()
        let f = try fixture(timeout: 0.1, clock: clock)
        defer {
            f.bridge.stop()
            f.listener.invalidate()
        }
        try await start(f.bridge)
        let decided = Task { await self.decide(f.bridge, self.claimedFlow(f.token)) }
        _ = try await waitForPrompt(f)
        await clock.waitForSleepers(2)  // the alert's deadline and the poll for its answer, once the service said "pending"
        clock.advance(by: 0.1)
        let result = await decided.value
        #expect(result == .deny)
        try await waitUntilPromptsGone(f)
    }

    /// A cancelled request never completes, and its late admission is retired again. The completion is checked once the service has
    /// retired the prompt, which happens only after the bridge saw the late admission reply: no wait for a negative.
    @Test("a cancel suppresses the decision and cleans up the late admission")
    func cancelSuppressesDecisionAndCleansLateAdmission() async throws {
        let f = try fixture()
        defer {
            f.bridge.stop()
            f.listener.invalidate()
        }
        try await start(f.bridge)
        let input = claimedFlow(f.token)
        let completions = LockedBox(0)
        f.bridge.decide(input) { _ in completions.value += 1 }
        f.bridge.cancel(flowID: input.id)
        try await waitUntilPromptsGone(f)
        _ = f.bridge.unbuildableEnvelopeCount  // a read on the bridge queue: everything it was told so far has been handled
        #expect(completions.value == 0, "a cancelled request must not complete")
    }

    @Test("a wrong daemon code pin cannot complete the ready handshake")
    func wrongServerCodePinCannotCompleteReadyHandshake() async throws {
        let f = try fixture()
        defer {
            f.bridge.stop()
            f.listener.invalidate()
        }
        let incorrect = try XPCDecisionBridge(
            endpoint: f.listener.listener.endpoint, daemonPin: .codeDirectoryHash(Data(repeating: 0, count: 20)), handshakeDuration: 0.5)
        defer { incorrect.stop() }
        await #expect(throws: (any Error).self, "Wrong daemon code identity accepted") { try await start(incorrect) }
    }

    @Test("a wrong provider code pin is rejected by the listener")
    func wrongProviderCodePinIsRejectedByListener() async throws {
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
        await #expect(throws: (any Error).self, "Server accepted wrong provider code identity") { try await start(client) }
    }

    @Test("a stop fails open for the pending flows and closes the daemon's flow owner")
    func stopFailsOpenForPendingAndClosesDaemonFlowOwner() async throws {
        // Fail-open (27 October 2026): a flow the service can no longer decide is allowed, not denied.
        let f = try fixture()
        defer { f.listener.invalidate() }
        try await start(f.bridge)
        let pendingDecision = Task { await self.decide(f.bridge, self.claimedFlow(f.token)) }
        _ = try await waitForPrompt(f)
        f.bridge.stop()
        let result = await pendingDecision.value
        #expect(result == .allow)
        try await waitUntilPromptsGone(f)
    }

    @Test("the provider transport forwards the supplied counters and closes the history")
    func actualProviderTransportForwardsSuppliedCountersAndClosesHistory() async throws {
        // Synthetic observations exercise transport; no claim of an activated NE report is made.
        let history = try statistics()
        let f = try fixture(policy: Policy(rules: [Rule(id: "allow", action: .allow)]), traffic: history)
        defer {
            f.bridge.stop()
            f.listener.invalidate()
        }
        try await start(f.bridge)
        let input = claimedFlow(f.token)
        let result = await decide(f.bridge, input)
        #expect(result == .allow)
        f.bridge.report(flowID: input.id, disposition: .allow, sent: 100, received: 200, closed: false, observedAt: testObservedAt)
        // Must not regress accepted cumulative state.
        f.bridge.report(flowID: input.id, disposition: .allow, sent: 50, received: 50, closed: false, observedAt: testObservedAt)
        // The clock was set back meanwhile, which says nothing about the order of the reports.
        let earlier = testObservedAt.addingTimeInterval(-3_600)
        f.bridge.report(flowID: input.id, disposition: .allow, sent: 300, received: 400, closed: true, observedAt: earlier)
        let entry = try await waitForClosedEntry(history, viewer: f.principal.userID)
        #expect(entry.latest?.closed == true)
        let snapshot = try await history.historySnapshot(userID: f.principal.userID)
        #expect(snapshot.totalTraffic.sent == 300)
        #expect(snapshot.totalTraffic.received == 400)
        #expect(snapshot.connections.first?.descriptor.historicalVerdict == .allowed)
        #expect(snapshot.connections.first?.descriptor.verifiedHostnames.isEmpty == true)
    }

    /// A dropped flow gets no statistics or close report from the OS; the provider reports the denial itself as a closed,
    /// empty flow. Regression for the VM test where denied connections never appeared in the history.
    @Test("denied flows reach the history with their rule")
    func deniedFlowsReachTheHistoryWithTheirRule() async throws {
        let history = try statistics()
        let f = try fixture(policy: Policy(rules: [Rule(id: "deny-test", action: .deny)]), traffic: history)
        defer {
            f.bridge.stop()
            f.listener.invalidate()
        }
        try await start(f.bridge)
        let input = claimedFlow(f.token)
        let result = await decide(f.bridge, input)
        #expect(result == .deny)
        f.bridge.report(flowID: input.id, disposition: .deny, sent: 0, received: 0, closed: true, observedAt: testObservedAt)
        let entry = try await waitForClosedEntry(history, viewer: f.principal.userID)
        #expect(entry.descriptor.historicalVerdict == .denied)
        #expect(entry.descriptor.historicalRuleID == "deny-test")
    }

    /// Real time, on purpose: the bridge dates its own denial report with its clock, and the history refuses a report dated in the past,
    /// so this one test cannot run on a `ManualClock`.
    @Test("an unanswered alert's denial reaches the history")
    func anUnansweredAlertsDenialReachesTheHistory() async throws {
        let history = try statistics()
        let f = try fixture(timeout: 0.3, traffic: history)
        defer {
            f.bridge.stop()
            f.listener.invalidate()
        }
        try await start(f.bridge)
        let input = claimedFlow(f.token)
        let result = await decide(f.bridge, input)
        #expect(result == .deny)
        // The bridge reports this denial itself; the provider's own report that follows is a no-op.
        f.bridge.report(flowID: input.id, disposition: .deny, sent: 0, received: 0, closed: true, observedAt: testObservedAt)
        let entry = try await waitForClosedEntry(history, viewer: f.principal.userID)
        #expect(entry.descriptor.historicalVerdict == .denied)
        #expect(entry.descriptor.historicalRuleID == nil)
        let connections = try await history.historySnapshot(userID: f.principal.userID).connections
        #expect(connections.count == 1)
    }

    /// The statistics store that answers the history, in a directory removed when the test ends.
    func statistics() throws -> TrafficStatsHub {
        let directory = try scratch.directory()
        return try TrafficStatsHub(directory: directory, key: SymmetricKey(data: Data(repeating: 7, count: 32)), durable: false)
    }
    func waitForClosedEntry(_ history: TrafficStatsHub, viewer: UInt32) async throws -> ConnectionRecord {
        var found: ConnectionRecord?
        await until("the closed flow reaches the history") {
            found = try? await history.historySnapshot(userID: viewer).connections.first.flatMap { $0.latest?.closed == true ? $0 : nil }
            return found != nil
        }
        return try #require(found)
    }

    @Test("a stopped bridge fails open without an RPC")
    func stoppedBridgeFailsOpenWithoutRPC() async throws {
        let f = try fixture()
        defer { f.listener.invalidate() }
        try await start(f.bridge)
        f.bridge.stop()
        let result = await decide(f.bridge, claimedFlow(f.token))
        #expect(result == .allow, "a stopped bridge must never block the machine's connections")
    }

    /// Regression for the live outage: the daemon went away while the filter ran, and every connection was denied.
    @Test("a service that disappears allows the pending flows, reports the failure and keeps allowing")
    func serviceDisappearingAllowsPendingReportsFailureAndKeepsAllowing() async throws {
        let f = try fixture()
        try await start(f.bridge)
        let failed = Occurrence()
        f.bridge.setFailureHandler { _ in failed.fulfill() }
        let pendingDecision = Task { await self.decide(f.bridge, self.claimedFlow(f.token)) }
        _ = try await waitForPrompt(f)
        f.listener.invalidate()  // the service disappears
        let result = await pendingDecision.value
        #expect(result == .allow)
        await failed.wait(timeout: .seconds(2), "the provider is told the service is gone")
        let later = await decide(f.bridge, claimedFlow(f.token))
        #expect(later == .allow)
    }

    /// The one timeout that blocks: the service said "pending" (an alert is open) and nobody answered in time.
    @Test("an open alert that nobody answers is still denied")
    func anOpenAlertThatNobodyAnswersIsStillDenied() async throws {
        let clock = ManualClock()
        let f = try fixture(timeout: 0.3, clock: clock)
        defer {
            f.bridge.stop()
            f.listener.invalidate()
        }
        try await start(f.bridge)
        let decided = Task { await self.decide(f.bridge, self.claimedFlow(f.token)) }
        _ = try await waitForPrompt(f)
        await clock.waitForSleepers(2)  // the alert's deadline and the poll for its answer
        clock.advance(by: 0.3)
        let result = await decided.value
        #expect(result == .deny)
    }
}
