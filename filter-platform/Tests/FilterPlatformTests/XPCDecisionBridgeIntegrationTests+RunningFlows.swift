import Darwin
import Foundation
import PolicyCore
import PolicyService
import PolicyWire
import PortsTestSupport
import SharedTestSupport
import Testing

@testable import FilterPlatform

/// `ProviderRPC.flowsToEnd`: a connection the policy allowed ends when the policy forbids it, against the service's real coordinator.
extension XPCDecisionBridgeIntegrationTests {
    /// The regression this exists for: Block Everything left a running download at full speed. The OS may report the end of a dropped flow
    /// with either verdict; the history keeps the allowed one with the last byte counts.
    @Test("Block Everything and a new deny rule end running flows, and their history closes")
    func blockEverythingAndADenyRuleEndRunningFlows() async throws {
        let history = try statistics()
        let f = try fixture(policy: Policy(rules: [Rule(id: "allow", action: .allow)]), traffic: history)
        defer {
            f.bridge.stop()
            f.listener.invalidate()
        }
        let ended = LockedBox<[UUID]>([])
        f.bridge.setEndHandler { ids in ended.value += ids }
        try await start(f.bridge)
        let (first, second) = (claimedFlow(f.token), claimedFlow(f.token, host: "192.0.2.8"))
        #expect(await decide(f.bridge, first) == .allow)
        #expect(await decide(f.bridge, second) == .allow)
        var deny = Rule(id: "deny", action: .deny, destination: Destination(.ip, "192.0.2.7"))
        deny.priority = 1
        try await f.coordinator.replacePolicy(Policy(rules: [Rule(id: "allow", action: .allow), deny]), pending: .reevaluate)
        await until("the denied flow ends") { ended.value == [first.id] }
        f.bridge.report(flowID: first.id, disposition: .deny, sent: 300, received: 400, closed: true, observedAt: testObservedAt)
        let entry = try await waitForClosedEntry(history, viewer: f.principal.userID)
        #expect(entry.descriptor.historicalVerdict == .allowed)
        #expect(entry.latest?.cumulative.sent == 300)
        await f.coordinator.setControls(TrafficControls(blockAllTraffic: true))
        await until("Block Everything ends the other flow") { ended.value == [first.id, second.id] }
    }

    /// The service allowed the flow and forbade it before its first answer reached the bridge, so the flow never starts. Without a close
    /// report of the OS a dropped flow is retired after two seconds, and the bridge asks again after every answer.
    @Test("a flow forbidden before its answer arrives is denied, and one without a close report is retired")
    func aFlowForbiddenBeforeItsAnswerArrivesIsDenied() async throws {
        let clock = ManualClock()
        let service = ScriptedProviderService()
        defer { service.invalidate() }
        let bridge = try XPCDecisionBridge(endpoint: service.endpoint, daemonPin: pin, clock: clock)
        defer { bridge.stop() }
        let ended = LockedBox<[UUID]>([])
        bridge.setEndHandler { ids in ended.value += ids }
        try await start(bridge)
        let waiting = claimedFlow(token)
        let verdict = Task { await self.decide(bridge, waiting) }
        await until("the service holds the request") { service.heldCount == 1 }
        try await service.end([waiting.id])
        #expect(await verdict.value == .deny)
        #expect(ended.value.isEmpty)
        let running = claimedFlow(token)
        service.evaluate = .reply(try ScriptedProviderService.evaluation(state: "decided", flowID: running.id, action: "allow"), nil)
        #expect(await decide(bridge, running) == .allow)
        try await service.end([running.id, UUID()])
        await until("the running flow is handed over") { ended.value == [running.id] }
        clock.advance(by: 2)
        await until("the flow is retired") { service.retired.contains(running.id.uuidString) }
    }

    /// The service let go of it, because its process was gone and it had never reported.
    @Test("a flow whose first report is refused is handed back, and counts on when it is told again")
    func aForgottenFlowIsHandedBack() async throws {
        let history = try statistics()
        let f = try fixture(policy: Policy(rules: [Rule(id: "allow", action: .allow)]), traffic: history)
        defer {
            f.bridge.stop()
            f.listener.invalidate()
        }
        let forgotten = LockedBox<[UUID]>([])
        f.bridge.setForgottenHandler { id in forgotten.value += [id] }
        try await start(f.bridge)
        let flow = claimedFlow(f.token)
        #expect(await decide(f.bridge, flow) == .allow)
        await f.coordinator.forgetEnded([flow.id.uuidString])
        f.bridge.report(flowID: flow.id, disposition: .allow, sent: 1, received: 1, closed: false, observedAt: testObservedAt)
        await until("the flow is handed back") { forgotten.value == [flow.id] }
        let again = LockedBox<FlowAnswer?>(nil)
        f.bridge.readmit(flow, as: .allowed) { again.value = $0 }
        await until("the service knows it again") { again.value == .allow }
        f.bridge.report(flowID: flow.id, disposition: .allow, sent: 0, received: 0, closed: false, observedAt: testObservedAt)
        f.bridge.report(flowID: flow.id, disposition: .allow, sent: 30, received: 40, closed: true, observedAt: testObservedAt)
        let entry = try await waitForClosedEntry(history, viewer: f.principal.userID)
        #expect(entry.latest?.cumulative == TrafficCounter(sent: 30, received: 40))
        #expect(forgotten.value.count == 1)
    }

    /// A rule that ends nothing was followed by five seconds in which Block Everything did not reach the running flows.
    @Test("a change that ends no flow does not hold up the next one")
    func aChangeThatEndsNoFlowDoesNotHoldUpTheNextOne() async throws {
        let service = ScriptedProviderService()
        defer { service.invalidate() }
        let bridge = try XPCDecisionBridge(endpoint: service.endpoint, daemonPin: pin, clock: ManualClock())
        defer { bridge.stop() }
        let ended = LockedBox<[UUID]>([])
        bridge.setEndHandler { ids in ended.value += ids }
        try await start(bridge)
        let running = claimedFlow(token)
        service.evaluate = .reply(try ScriptedProviderService.evaluation(state: "decided", flowID: running.id, action: "allow"), nil)
        #expect(await decide(bridge, running) == .allow)
        try await service.end([])
        try await service.end([running.id])
        await until("the running flow is handed over") { ended.value == [running.id] }
    }

    private func readmit(_ bridge: XPCDecisionBridge, _ flow: CapturedFlow, as state: RunningFlow) async -> FlowAnswer {
        await withCheckedContinuation { continuation in bridge.readmit(flow, as: state) { continuation.resume(returning: $0) } }
    }

    /// Flows that opened before this connection to the service, against the real coordinator in Ask mode: a rule decides them, nobody is
    /// asked about the others, and one that the service allowed before ends later like any other.
    @Test("flows that run already are decided without an alert and can be ended later")
    func flowsThatRunAlreadyAreDecidedWithoutAnAlert() async throws {
        let f = try fixture(policy: Policy(rules: [Rule(id: "deny", action: .deny, destination: Destination(.ip, "192.0.2.7"))]))
        defer {
            f.bridge.stop()
            f.listener.invalidate()
        }
        let ended = LockedBox<[UUID]>([])
        f.bridge.setEndHandler { ids in ended.value += ids }
        try await start(f.bridge)
        #expect(await readmit(f.bridge, claimedFlow(f.token), as: .undecided) == .deny)
        #expect(await readmit(f.bridge, claimedFlow(f.token), as: .allowed) == .deny)
        let other = claimedFlow(f.token, host: "192.0.2.8")
        #expect(await readmit(f.bridge, other, as: .undecided) == .allow)
        #expect(await f.coordinator.pendingCount == 0)
        #expect(await readmit(f.bridge, claimedFlow(f.token, family: AF_INET6), as: .undecided) == .undecided(.allow), "no envelope, no question")
        await f.coordinator.setControls(TrafficControls(blockAllTraffic: true))
        await until("Block Everything ends it") { ended.value == [other.id] }
    }

    /// The order to end a flow overtook the answer to the question about it and was lost, so the flow ran on.
    @Test("a running flow forbidden while it is asked about ends")
    func aRunningFlowForbiddenWhileItIsAskedAboutEnds() async throws {
        let clock = ManualClock()
        let service = ScriptedProviderService()
        defer { service.invalidate() }
        let bridge = try XPCDecisionBridge(endpoint: service.endpoint, daemonPin: pin, clock: clock)
        defer { bridge.stop() }
        try await start(bridge)
        let (forbidden, next) = (claimedFlow(token), claimedFlow(token))
        let answer = Task { await self.readmit(bridge, forbidden, as: .undecided) }
        await until("the service holds the question") { service.heldCount == 1 }
        try await service.end([forbidden.id])
        try await service.end([UUID()])  // the bridge asks for more only after it took the first order in
        service.releaseHeld(try ScriptedProviderService.evaluation(state: "decided", flowID: forbidden.id, action: "allow"), nil)
        #expect(await answer.value == .deny)
        service.evaluate = .reply(try ScriptedProviderService.evaluation(state: "decided", flowID: next.id, action: "allow"), nil)
        #expect(await readmit(bridge, next, as: .undecided) == .allow, "the order was for one flow")
        clock.advance(by: 2)
        await until("the ended flow is retired") { service.retired == [forbidden.id.uuidString] }
    }

    /// One question at a time, and a refused one leaves the flow alone and does not hold up the next.
    @Test("flows that run already are asked about one by one")
    func flowsThatRunAlreadyAreAskedAboutOneByOne() async throws {
        let service = ScriptedProviderService()
        defer { service.invalidate() }
        let bridge = try XPCDecisionBridge(endpoint: service.endpoint, daemonPin: pin, clock: ManualClock())
        defer { bridge.stop() }
        try await start(bridge)
        let answers = LockedBox<[FlowAnswer]>([])
        for _ in 0..<2 { bridge.readmit(claimedFlow(token), as: .undecided) { answers.value.append($0) } }
        await until("the first question arrives") { service.heldCount == 1 }
        _ = bridge.unbuildableEnvelopeCount  // a read on the bridge queue: both flows are queued
        #expect(service.heldCount == 1)
        service.evaluate = .reply(nil, "refused")
        service.releaseHeld(nil, "refused")
        await until("both flows are answered") { answers.value.count == 2 }
        #expect(answers.value.allSatisfy { $0 == .undecided(.allow) })
    }
}
