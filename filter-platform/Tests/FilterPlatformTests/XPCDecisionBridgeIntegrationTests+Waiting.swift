import Clocks
import Foundation
import PolicyWire
import PortsTestSupport
import SharedTestSupport
import Testing

@testable import FilterPlatform

/// A clock on which every sleep ends as late as its tolerance allows, which macOS may do to any timer.
private struct LateClock: WallClock {
    let manual: ManualClock
    func now() -> Date { manual.now() }
    func uptime() -> TimeInterval { manual.uptime() }
    func elapsed() -> TimeInterval { manual.elapsed() }
    func sleep(until deadline: Date, tolerance: TimeInterval) async throws {
        try await manual.sleep(until: deadline.addingTimeInterval(tolerance), tolerance: 0)
    }
    func sleep(untilUptime deadline: TimeInterval, tolerance: TimeInterval) async throws {
        try await manual.sleep(untilUptime: deadline + tolerance, tolerance: 0)
    }
    func sleep(untilElapsed deadline: TimeInterval, tolerance: TimeInterval) async throws {
        try await manual.sleep(untilElapsed: deadline + tolerance, tolerance: 0)
    }
}

/// A flow that waits for a person's answer: the bridge leaves one call open with the service instead of asking four times a second (R-30).
extension XPCDecisionBridgeIntegrationTests {
    private func waitingFlow() -> CapturedFlow {
        CapturedFlow(
            id: UUID(), sourceAppAuditToken: token, sourceProcessAuditToken: token, direction: .outgoing, transport: .tcp, socketFamily: AF_INET,
            socketType: SOCK_STREAM, socketProtocol: IPPROTO_TCP, remote: CapturedEndpoint(host: "192.0.2.7", port: 443), assertedHostname: nil,
            observedAt: testObservedAt)
    }

    @Test("an open question is asked about once and its answer ends the wait at once", .timeLimit(.minutes(1)))
    func anOpenQuestionIsOneCall() async throws {
        let service = ScriptedProviderService()
        defer { service.invalidate() }
        service.evaluate = .reply(try ScriptedProviderService.evaluation(state: "pending"), nil)
        service.poll = .silent
        // Nothing here moves the clock, so whatever arrives was not waited for.
        let clock = ManualClock()
        let bridge = try XPCDecisionBridge(endpoint: service.endpoint, daemonPin: pin, clock: clock)
        defer { bridge.stop() }
        try await start(bridge)
        let flow = waitingFlow()
        async let verdict = decide(bridge, flow)
        await until("the bridge asks for the decision") { service.pollCount == 1 }
        // Only the flow's own deadline is left to wait for.
        #expect(clock.secondsUntilNextWake == 29)
        service.releaseHeld(try ScriptedProviderService.evaluation(state: "decided", flowID: flow.id, action: "allow"), nil)
        #expect(await verdict == .allow)
        #expect(service.pollCount == 1)
    }

    @Test("an older service, which answers at once that the flow still waits, is asked again after a pause", .timeLimit(.minutes(1)))
    func anOlderServiceIsAskedAgain() async throws {
        let service = ScriptedProviderService()
        defer { service.invalidate() }
        let pending = try ScriptedProviderService.evaluation(state: "pending")
        service.evaluate = .reply(pending, nil)
        service.poll = .reply(pending, nil)
        let clock = ManualClock()
        let bridge = try XPCDecisionBridge(endpoint: service.endpoint, daemonPin: pin, clock: clock)
        defer { bridge.stop() }
        try await start(bridge)
        let flow = waitingFlow()
        async let verdict = decide(bridge, flow)
        for asked in 1...3 {
            await clock.waitForNextWake(in: 0.25)
            #expect(service.pollCount == asked)
            clock.advance(by: 0.25)
        }
        service.poll = .reply(try ScriptedProviderService.evaluation(state: "decided", flowID: flow.id, action: "deny"), nil)
        while service.pollCount < 5, clock.secondsUntilNextWake != nil, !Task.isCancelled {
            if clock.secondsUntilNextWake == 0.25 { clock.advance(by: 0.25) }
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(await verdict == .deny)
    }

    @Test("an answer that comes after the flow timed out changes nothing", .timeLimit(.minutes(1)))
    func aLateAnswer() async throws {
        let service = ScriptedProviderService()
        defer { service.invalidate() }
        service.evaluate = .reply(try ScriptedProviderService.evaluation(state: "pending"), nil)
        service.poll = .silent
        service.reportAck = true
        let clock = ManualClock()
        let bridge = try XPCDecisionBridge(endpoint: service.endpoint, daemonPin: pin, clock: clock)
        defer { bridge.stop() }
        try await start(bridge)
        let flow = waitingFlow()
        async let verdict = decide(bridge, flow)
        await until("the bridge asks for the decision") { service.pollCount == 1 }
        clock.advance(by: 29)
        #expect(await verdict == .deny, "nobody answered")
        await until("the flow is retired") { service.retired == [flow.id.uuidString] }
        // The service ends the call because the flow is gone.
        service.releaseHeld(try ScriptedProviderService.evaluation(state: "pending"), nil)
        try await Task.sleep(for: .milliseconds(100))
        #expect(service.retired == [flow.id.uuidString])
        #expect(service.pollCount == 1)
    }

    /// The provider gives up on the bridge after 30 seconds and lets the flow go on, so a denial that comes with it or after it is lost.
    @Test("a question nobody answered is denied well before the provider gives up, however late macOS fires the timer", .timeLimit(.minutes(1)))
    func anUnansweredQuestionIsDeniedBeforeTheBackstop() async throws {
        let service = ScriptedProviderService()
        defer { service.invalidate() }
        service.evaluate = .reply(try ScriptedProviderService.evaluation(state: "pending"), nil)
        service.poll = .silent
        let clock = ManualClock()
        let bridge = try XPCDecisionBridge(endpoint: service.endpoint, daemonPin: pin, clock: LateClock(manual: clock))
        defer { bridge.stop() }
        try await start(bridge)
        let verdict = LockedBox<BridgeVerdict?>(nil)
        bridge.decide(waitingFlow()) { verdict.value = $0.verdict }
        await until("the bridge asks for the decision") { service.pollCount == 1 }
        await clock.waitForSleepers()
        clock.advance(by: FlowDecisionTable<CapturedFlow>.backstop(for: .tcp) - 0.5)
        await until("the flow is denied") { verdict.value != nil }
        #expect(verdict.value == .deny)
    }
}
