import Foundation
import NetworkExtension
import Testing

@testable import FilterPlatform

/// Allowed flows that macOS never reports, because they closed while they waited for their verdict.
extension FilterDataProviderTests {
    private func provider(_ bridge: FakeDecisionBridge, room: Int) async throws -> RecordingFilterProvider {
        let provider = RecordingFilterProvider(bridges: [bridge])
        provider.maximumRunning = room
        provider.spareFlows = 0
        try await provider.startAndWaitForBridge()
        return provider
    }

    /// Kept for ever they filled the tables, and then every new flow got the fail mode's verdict.
    @Test("the oldest flow that never reported makes room, one that reported does not")
    func theOldestSilentFlowMakesRoom() async throws {
        let bridge = FakeDecisionBridge(answer: .immediately(.allow))
        let provider = try await provider(bridge, room: 3)
        let flows = (0..<5).map { _ in socketFlow() }
        for flow in flows.prefix(3) { #expect(kind(provider.handleNewFlow(flow)) == "allow") }
        provider.handle(StubFilterReport(flow: flows[0], action: .allow, event: .statistics, inbound: 1))
        provider.settle()
        for flow in flows.suffix(2) { #expect(kind(provider.handleNewFlow(flow)) == "allow") }
        provider.settle()
        #expect(bridge.cancelled == [flows[1].identifier, flows[2].identifier])
        #expect(provider.updated.isEmpty && provider.resumed.isEmpty, "none is cut")
        bridge.end([flows[0].identifier, flows[3].identifier, flows[4].identifier])
        provider.settle()
        #expect(provider.updated.map(\.flowID) == [flows[0], flows[3], flows[4]].map(\.identifier), "the others can still be ended")
        await provider.stopAndWait()
    }

    @Test("a flow without a decision does not make room")
    func anUndecidedFlowDoesNotMakeRoom() async throws {
        let bridge = FakeDecisionBridge()
        let provider = try await provider(bridge, room: 1)
        for _ in 0..<256 { _ = provider.handleNewFlow(socketFlow()) }
        for _ in 0..<2 { #expect(kind(provider.handleNewFlow(socketFlow())) == "allow") }
        provider.settle()
        #expect(bridge.cancelled.isEmpty)
        await provider.stopAndWait()
    }

    /// It is judged by the policy of now: a block made meanwhile ends it.
    @Test("a flow that made room and reports after all is asked about again", arguments: [BridgeVerdict.allow, .deny])
    func aFlowThatMadeRoomIsToldAgain(verdict: BridgeVerdict) async throws {
        let bridge = FakeDecisionBridge(answer: .immediately(.allow))
        let provider = try await provider(bridge, room: 1)
        let (open, other) = (socketFlow(), socketFlow())
        for flow in [open, other] { _ = provider.handleNewFlow(flow) }
        provider.settle()
        #expect(bridge.cancelled == [open.identifier])
        for bytes in [10, 20] { provider.handle(StubFilterReport(flow: open, action: .allow, event: .statistics, inbound: bytes)) }
        provider.settle()
        #expect(bridge.readmitted.map(\.id) == [open.identifier])
        #expect(bridge.readmitted.first?.state == .allowed)
        bridge.readmitted.first?.answer(FlowAnswer(verdict: verdict))
        provider.settle()
        #expect(provider.updated.map(\.flowID) == (verdict == .deny ? [open.identifier] : []))
        let last = try #require(bridge.reports.last)
        #expect(last == .init(flowID: open.identifier, disposition: verdict, sent: 0, received: 0, closed: verdict == .deny), "nothing was counted before")
        await provider.stopAndWait()
    }

    @Test("a flow the service let go of is asked about again and keeps running")
    func aForgottenFlowIsToldAgain() async throws {
        let bridge = FakeDecisionBridge(answer: .immediately(.allow))
        let provider = try await provider(bridge, room: 10)
        let flow = socketFlow()
        _ = provider.handleNewFlow(flow)
        provider.settle()
        bridge.forget(flow.identifier)
        bridge.forget(UUID())
        provider.settle()
        #expect(bridge.readmitted.map(\.id) == [flow.identifier])
        bridge.readmitted.first?.answer(.allow)
        provider.settle()
        #expect(bridge.reports == [.init(flowID: flow.identifier, disposition: .allow, sent: 0, received: 0, closed: false)])
        #expect(provider.updated.isEmpty)
        await provider.stopAndWait()
    }
}
