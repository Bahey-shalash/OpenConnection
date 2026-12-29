import Foundation
import NetworkExtension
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
}
