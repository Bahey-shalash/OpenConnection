import Foundation
import PolicyCore
import PolicyWire
import ProcessIdentityBoundary
import Testing

@testable import PolicyService

/// A rule for a raw IP protocol number needs the number macOS reports, which nothing passed on, so it never matched (F-15 of the December 2026 audit).
extension ProviderFlowSessionIntegrationTests {
    private func action(_ transport: Transport, _ number: UInt8?, _ rig: FeedRig) async throws -> Action? {
        try await rig.session.evaluate(
            ProviderFlowEnvelope(
                id: UUID(), sourceAppAuditToken: try AuditProcessIdentity.currentProcessAuditToken(), direction: .outgoing, transport: transport,
                protocolNumber: number, remoteAddress: "203.0.113.10", observedAt: rig.clock.now())
        ).decision?.action
    }

    @Test("a rule for a protocol number decides the connections of that protocol")
    func aRuleForAProtocolNumberDecidesItsConnections() async throws {
        var gre = Rule(id: "gre", action: .deny)
        gre.transport = .other
        gre.protocolNumber = 47
        var ping6 = Rule(id: "ping6", action: .deny)
        ping6.protocolNumber = 58
        let rig = try FeedRig.make(scratch: scratch, rules: [gre, ping6])
        #expect(try await action(.other, 47, rig) == .deny)
        #expect(try await action(.other, 50, rig) == .allow)
        #expect(try await action(.icmp, 58, rig) == .deny)
        #expect(try await action(.icmp, 1, rig) == .allow)
        #expect(try await action(.other, nil, rig) == .allow, "a filter from before the number was carried")
    }
}
