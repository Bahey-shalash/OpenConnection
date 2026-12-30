import Foundation
import PolicyCore
import PolicyWire
import ProcessIdentityBoundary
import Testing

@testable import PolicyService

/// A connection that arrives at this Mac comes from a port the other side picks anew every time. Found in the test VM: the question named
/// that port, so a rule for it never matched again, and every attempt asked anew.
extension ProviderFlowSessionIntegrationTests {
    private func arrive(at port: UInt16, from remotePort: UInt16, _ rig: FeedRig) async throws -> ProviderEvaluation {
        try await rig.session.evaluate(
            ProviderFlowEnvelope(
                id: UUID(), sourceAppAuditToken: try AuditProcessIdentity.currentProcessAuditToken(), direction: .incoming, transport: .tcp,
                remoteAddress: "203.0.113.10", remotePort: remotePort, localPort: port, observedAt: rig.clock.now()))
    }

    @Test("attempts to reach one port of this Mac are one question about that port")
    func attemptsToReachOnePortAreOneQuestion() async throws {
        let rig = try FeedRig.make(scratch: scratch, mode: .interactive)
        for remotePort: UInt16 in [50_001, 50_002] { #expect(try await arrive(at: 5_900, from: remotePort, rig).state == .pending) }
        #expect(try await arrive(at: 22, from: 50_003, rig).state == .pending)
        let prompts = await rig.coordinator.outstandingPrompts(for: AgentPrincipal(userID: rig.user, sessionID: ""))
        #expect(prompts.compactMap(\.flow.servicePort).sorted() == [22, 5_900])
        #expect(prompts.first { $0.flow.servicePort == 5_900 }?.attempts == 2)
    }

    @Test("the history names the port of this Mac that was reached")
    func theHistoryNamesThePortThatWasReached() async throws {
        let rig = try FeedRig.make(scratch: scratch)
        #expect(try await arrive(at: 5_900, from: 50_001, rig).decision?.action == .allow)
        #expect(try await rig.rows().map(\.remotePort) == [5_900])
        let hub = try #require(rig.hub)
        #expect(
            try await hub.connections(userID: rig.user, TrafficConnectionsQuery()).map(\.direction) == [.incoming],
            "a connection that came in is told from one that went out")
    }
}
