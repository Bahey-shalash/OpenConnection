import Foundation
import NetworkExtension
import PortsTestSupport
import Testing

@testable import FilterPlatform

/// Flows that run already when the policy starts to forbid them.
extension FilterDataProviderTests {
    /// Allowed flows are dropped when the service ends them: the one answered at once and the one answered after a pause. Flows that are
    /// denied, closed or unknown are left alone, and a second ending of the same flow does nothing.
    @Test("a running flow is dropped when the service ends it")
    func aRunningFlowIsDroppedWhenTheServiceEndsIt() async throws {
        let bridge = FakeDecisionBridge(answer: .immediately(.allow))
        let provider = RecordingFilterProvider(bridges: [bridge])
        try await provider.startAndWaitForBridge()
        let (first, other, closed) = (socketFlow(), socketFlow(), socketFlow())
        for flow in [first, other, closed] { #expect(kind(provider.handleNewFlow(flow)) == "allow") }
        provider.handle(StubFilterReport(flow: closed, action: .allow, event: .flowClosed))
        provider.settle()
        bridge.end([first.identifier, closed.identifier, UUID()])
        bridge.end([first.identifier])
        provider.settle()
        #expect(provider.updated.map(\.flowID) == [first.identifier])
        #expect(provider.updated.allSatisfy { $0.verdict.value(forKey: "_drop") as? Bool == true })
        await provider.stopAndWait()
    }

    @Test("a flow resumed after a pause can be ended, a denied one cannot")
    func aResumedFlowCanBeEnded() async throws {
        let bridge = FakeDecisionBridge()
        let provider = RecordingFilterProvider(bridges: [bridge])
        try await provider.startAndWaitForBridge()
        let (allowed, denied) = (socketFlow(), socketFlow())
        for flow in [allowed, denied] { #expect(kind(provider.handleNewFlow(flow)) == "pause") }
        bridge.completion(for: allowed.identifier)?(.allow)
        bridge.completion(for: denied.identifier)?(.deny)
        provider.settle()
        bridge.end([allowed.identifier, denied.identifier])
        provider.settle()
        #expect(provider.updated.map(\.flowID) == [allowed.identifier])
        await provider.stopAndWait()
    }

    /// A flow opened before the service was reachable is asked about once a bridge connects. A flow the service allowed is asked about
    /// again when the service comes back, as one that is counted already.
    @Test("open flows are asked about when a bridge connects")
    func openFlowsAreAskedAboutWhenABridgeConnects() async throws {
        let clock = ManualClock()
        let unreachable = [FakeDecisionBridge(startError: XPCBridgeError.notReady), FakeDecisionBridge(startError: XPCBridgeError.notReady)]
        let second = FakeDecisionBridge(answer: .immediately(.allow))
        let provider = RecordingFilterProvider(bridges: unreachable + [second], clock: clock)
        try await provider.startAndWaitForBridge()
        await provider.outlastTheHold(clock)
        let (early, closed) = (socketFlow(), socketFlow())
        for flow in [early, closed] { #expect(kind(provider.handleNewFlow(flow)) == "allow") }
        provider.handle(StubFilterReport(flow: closed, action: .allow, event: .flowClosed))
        await clock.waitForSleepers(1)
        clock.advance(by: 2)
        await provider.waitUntil("the early flow is asked about") { !second.readmitted.isEmpty }
        #expect(second.readmitted.map(\.id) == [early.identifier])
        #expect(second.readmitted.first?.state == .undecided)
        let later = socketFlow()
        #expect(kind(provider.handleNewFlow(later)) == "allow")
        second.readmitted.first?.answer(.deny)
        provider.settle()
        #expect(provider.updated.map(\.flowID) == [early.identifier])
        #expect(second.reports.map(\.flowID) == [early.identifier], "the denial reaches the history as a closed flow")
        second.fail()
        provider.settle()
        await clock.waitForSleepers(1)
        clock.advance(by: 2)
        await provider.waitUntil("the allowed flow is asked about again") { second.readmitted.count == 2 }
        #expect(second.readmitted.last?.id == later.identifier)
        #expect(second.readmitted.last?.state == .allowed)
        await provider.stopAndWait()
    }

    /// A full table lets a flow through only until the service is asked, and a flow that closes meanwhile is retired there.
    @Test("a flow beyond the full table is asked about at once")
    func aFlowBeyondTheFullTableIsAskedAboutAtOnce() async throws {
        let bridge = FakeDecisionBridge()
        let provider = RecordingFilterProvider(bridges: [bridge])
        try await provider.startAndWaitForBridge()
        for _ in 0..<256 { _ = provider.handleNewFlow(socketFlow()) }
        let (over, closing) = (socketFlow(), socketFlow())
        for flow in [over, closing] { #expect(kind(provider.handleNewFlow(flow)) == "allow") }
        #expect(bridge.readmitted.map(\.id) == [over.identifier, closing.identifier])
        provider.handle(StubFilterReport(flow: closing, action: .allow, event: .flowClosed))
        provider.settle()
        for asked in bridge.readmitted { asked.answer(asked.id == over.identifier ? .deny : .allow) }
        provider.settle()
        #expect(provider.updated.map(\.flowID) == [over.identifier])
        #expect(bridge.cancelled == [closing.identifier])
        await provider.stopAndWait()
    }

    /// The regression this exists for: the service answered a slow first question with a deny after the filter had stopped waiting, refused the
    /// second question meanwhile, and the forbidden flow ran on for as long as it was open.
    @Test("a flow the service gave no answer for is asked about again, less and less often, until it closes")
    func aFlowWithoutAnAnswerIsAskedAboutAgain() async throws {
        let clock = ManualClock()
        let bridge = FakeDecisionBridge()
        let provider = RecordingFilterProvider(bridges: [bridge], clock: clock)
        try await provider.startAndWaitForBridge()
        for _ in 0..<256 { _ = provider.handleNewFlow(socketFlow()) }
        let held = clock.sleeperCount
        let (denied, closing, silent) = (socketFlow(), socketFlow(), socketFlow())
        for flow in [denied, closing, silent] { _ = provider.handleNewFlow(flow) }
        for asked in bridge.readmitted { asked.answer(.undecided(.allow)) }
        provider.settle()
        await clock.waitForSleepers(held + 3)
        provider.handle(StubFilterReport(flow: closing, action: .allow, event: .flowClosed))
        provider.settle()
        clock.advance(by: 5)
        await provider.waitUntil("both open flows are asked about again") { bridge.readmitted.count == 5 }
        provider.settle()
        for asked in bridge.readmitted.dropFirst(3) { asked.answer(asked.id == denied.identifier ? .deny : .undecided(.allow)) }
        provider.settle()
        #expect(provider.updated.map(\.flowID) == [denied.identifier])
        for flow in bridge.decided { bridge.completion(for: flow.id)?(.deny) }
        provider.settle()
        for (index, delay) in [10.0, 20, 40, 80].enumerated() {
            await clock.waitForSleepers(1)
            clock.advance(by: delay)
            await provider.waitUntil("question \(index + 3) about the silent flow") { bridge.readmitted.count == 6 + index }
            provider.settle()
            bridge.readmitted.last?.answer(.undecided(.allow))
            provider.settle()
        }
        clock.advance(by: 1_000)
        provider.settle()
        #expect(bridge.readmitted.count == 9 && clock.sleeperCount == 0, "it gives up")
        await provider.stopAndWait()
    }

    @Test("a flow that closes while it waits is let go of, and a late allow does not bring it back")
    func aFlowThatClosesWhileItWaitsIsLetGoOf() async throws {
        let bridge = FakeDecisionBridge()
        let provider = RecordingFilterProvider(bridges: [bridge])
        try await provider.startAndWaitForBridge()
        let flow = socketFlow()
        #expect(kind(provider.handleNewFlow(flow)) == "pause")
        provider.handle(StubFilterReport(flow: flow, action: .drop, event: .flowClosed))
        provider.settle()
        #expect(provider.pendingCount == 0 && bridge.cancelled == [flow.identifier])
        #expect(provider.resumed.map(\.flowID) == [flow.identifier])
        bridge.completion(for: flow.identifier)?(.allow)
        provider.settle()
        bridge.end([flow.identifier])
        provider.settle()
        #expect(provider.resumed.count == 1 && provider.updated.isEmpty)
        await provider.stopAndWait()
    }

    /// macOS uses an identifier again now and then. The second flow was taken for a duplicate and got the fail mode's verdict, so a flow that
    /// a rule denies went through. Now it is a flow of its own, with its own decision, reports and end.
    @Test("a flow with the identifier of an earlier one is decided, reported and ended on its own")
    func aReusedIdentifierIsAFlowOfItsOwn() async throws {
        let bridge = FakeDecisionBridge(answer: .immediately(.allow))
        let provider = RecordingFilterProvider(bridges: [bridge])
        try await provider.startAndWaitForBridge()
        let earlier = socketFlow()
        let later = StubSocketFlow(id: earlier.identifier, token: earlier.sourceAppAuditToken, host: "192.0.2.8")
        _ = provider.handleNewFlow(earlier)
        _ = provider.handleNewFlow(later)
        let ids = bridge.decided.map(\.id)
        #expect(ids.count == 2 && ids.first == earlier.identifier && ids.last != earlier.identifier)
        #expect(bridge.cancelled == [earlier.identifier], "the service hears that the earlier one is over")
        provider.handle(StubFilterReport(flow: later, action: .allow, event: .statistics, inbound: 1))
        provider.settle()
        #expect(bridge.reports.map(\.flowID) == [ids.last])
        bridge.end([earlier.identifier])
        provider.settle()
        #expect(provider.updated.isEmpty)
        bridge.end(ids)
        provider.settle()
        #expect(provider.updated.count == 1)
        await provider.stopAndWait()
    }

    /// The program gave up while its flow waited, and macOS gave the identifier to a new flow. macOS knows both by that identifier, so an answer
    /// for the first one would let the second one through.
    @Test("a flow that waits is let go of when a new flow has its identifier")
    func aWaitingFlowIsLetGoOfWhenItsIdentifierIsReused() async throws {
        let bridge = FakeDecisionBridge()
        let provider = RecordingFilterProvider(bridges: [bridge])
        try await provider.startAndWaitForBridge()
        let earlier = socketFlow()
        let later = StubSocketFlow(id: earlier.identifier, token: earlier.sourceAppAuditToken, host: "192.0.2.8")
        #expect(kind(provider.handleNewFlow(earlier)) == "pause")
        #expect(kind(provider.handleNewFlow(later)) == "pause")
        #expect(bridge.cancelled == [earlier.identifier] && provider.pendingCount == 1)
        bridge.completion(for: earlier.identifier)?(.allow)
        provider.settle()
        #expect(provider.resumed.isEmpty, "the answer was for the first flow")
        bridge.completion(for: try #require(bridge.decided.last).id)?(.deny)
        provider.settle()
        #expect(provider.resumed.map { kind($0.verdict) } == ["drop"])
        await provider.stopAndWait()
    }
}
