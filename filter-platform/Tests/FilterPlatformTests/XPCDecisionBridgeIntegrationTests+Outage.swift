import Clocks
import Darwin
import Foundation
import NetworkExtension
import PolicyCore
import PolicyService
import PolicyWire
import PortsTestSupport
import SharedTestSupport
import Testing

@testable import FilterPlatform

/// The bridge when its service goes away, and the provider over real connections when another service takes its place.
extension XPCDecisionBridgeIntegrationTests {
    enum End: Sendable { case serviceGone, stopped }

    /// Regression for the live outage of 27 October 2026, and for the guess that replaced it: a lost bridge neither denies nor allows. It
    /// tells the provider which flows an alert was open for, and the daemon forgets them.
    @Test("a bridge that ends answers no flow and names those with an open question", arguments: [End.serviceGone, .stopped])
    func aBridgeThatEndsAnswersNoFlow(end: End) async throws {
        let clock = ManualClock()
        let f = try fixture(clock: clock)
        defer { f.listener.invalidate() }
        try await start(f.bridge)
        let left = LockedBox<Set<UUID>?>(nil)
        f.bridge.setFailureHandler { left.value = $0 }
        let answers = LockedBox(0)
        let flow = claimedFlow(f.token)
        f.bridge.decide(flow) { _ in answers.value += 1 }
        _ = try await waitForPrompt(f)
        await clock.waitForSleepers(2)  // the alert's deadline and the poll for its answer: the bridge knows of the alert
        if end == .serviceGone { f.listener.invalidate() } else { f.bridge.stop() }
        await until("the provider is told") { left.value != nil }
        #expect(left.value == [flow.id])
        f.bridge.decide(claimedFlow(f.token)) { _ in answers.value += 1 }
        #expect(clock.sleeperCount == 0, "no deadline is left")
        clock.advance(by: 60)
        _ = f.bridge.unbuildableEnvelopeCount  // a read on the bridge queue: everything before it has been handled
        #expect(answers.value == 0)
        try await waitUntilPromptsGone(f)
    }

    /// A silent service is the fail mode's case, but an alert was open for the flow before: it ends as one that nobody answered.
    @Test("a flow that waited before gets the time that is left, and an open question stays one", arguments: [(true, BridgeVerdict.deny), (false, .allow)])
    func aFlowThatWaitedBeforeGetsTheTimeThatIsLeft(questionWasOpen: Bool, expected: BridgeVerdict) async throws {
        let service = ScriptedProviderService()
        let clock = ManualClock()
        let bridge = try XPCDecisionBridge(endpoint: service.endpoint, daemonPin: pin, clock: clock)
        defer { bridge.stop() }
        try await start(bridge)
        let flow = CapturedFlow(
            id: UUID(), sourceAppAuditToken: token, sourceProcessAuditToken: token, direction: .outgoing, transport: .udp, socketFamily: AF_INET,
            socketType: SOCK_DGRAM, socketProtocol: IPPROTO_UDP, remote: CapturedEndpoint(host: "192.0.2.7", port: 443), observedAt: testObservedAt)
        let answer = LockedBox<BridgeVerdict?>(nil)
        bridge.decide(flow, after: EarlierWait(duration: 6.25, questionWasOpen: questionWasOpen)) { answer.value = $0.verdict }
        await clock.waitForSleepers()
        clock.advance(by: 0.7)
        #expect(clock.sleeperCount == 1 && answer.value == nil)
        clock.advance(by: 0.05)
        await until("seven seconds in all") { answer.value != nil }
        #expect(answer.value == expected)
    }

    /// The whole way with real connections: the service that goes away asks about the flow, the one that comes back has a rule against it.
    @Test("a connection that waited through a restart of the service is decided by the new one")
    func aConnectionThatWaitedIsDecidedByTheNewService() async throws {
        let f = try fixture()
        defer { f.bridge.stop() }
        let next = AuthenticatedProviderListener(
            listener: .anonymous(), pin: pin, coordinator: try PolicyCoordinator(policy: Policy(rules: [Rule(id: "deny", action: .deny)])))
        next.activate()
        defer { next.invalidate() }
        let endpoint = LockedBox(f.listener.listener.endpoint)
        let provider = LiveBridgeProvider { [pin] in try XPCDecisionBridge(endpoint: endpoint.value, daemonPin: pin) }
        try await provider.startAndWaitForBridge()
        #expect(VerdictKind.of(provider.handleNewFlow(StubSocketFlow(token: token))) == .pause)
        _ = try await waitForPrompt(f)
        endpoint.value = next.listener.endpoint
        f.listener.invalidate()
        await provider.waitUntil("the new service decides") { !provider.resumed.isEmpty }
        #expect(provider.resumed.map { VerdictKind.of($0.verdict) } == [.drop])
        #expect(provider.failMode.counts.withoutDecision == 0)
        await provider.stopAndWait()
    }
}

/// The recording provider over real bridges.
@available(macOS 15.4, *)
private final class LiveBridgeProvider: RecordingFilterProvider, @unchecked Sendable {
    private let make: () throws -> any DecisionBridge
    init(_ make: @escaping () throws -> any DecisionBridge) {
        self.make = make
        super.init(bridges: [])
    }
    override func makeBridge() throws -> DecisionBridge {
        noteAttempt()
        return try make()
    }
}
