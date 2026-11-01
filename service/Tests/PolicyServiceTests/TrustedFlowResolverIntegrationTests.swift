import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import ProcessIdentityBoundary
import ProcessIdentityTestSupport
import Security
import SharedTestSupport
import Testing

@testable import PolicyService

/// The flow resolver on the live identity resolver and this process's real audit token.
@Suite(.tags(.integration))
struct TrustedFlowResolverIntegrationTests {
    @Test("real audit identity can enter coordinator without promoting assertions")
    func realAuditIdentityCanEnterCoordinatorWithoutPromotingAssertions() async throws {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let input = AuditFlowInput(
            id: "real-token-synthetic-flow", sourceAppAuditToken: token, sourceProcessAuditToken: token, direction: .outgoing, transport: .tcp,
            remoteAddress: "2001:0db8::1", remotePort: 443, assertedHostname: "asserted.example", timestamp: Date(timeIntervalSince1970: 1_800_000_000))
        let result = try TrustedFlowResolver.ownProcess.resolve(input)
        #expect(result.flow.userID == getuid())
        #expect(result.flow.process.instanceID == result.primaryEvidence.subject.instanceID)
        #expect(result.flow.remoteAddress == "2001:db8::1")
        #expect(result.flow.verifiedHostnames == nil)
        #expect(result.flow.process.signatureTrusted == nil)
        #expect(result.flow.helper == nil)
        #expect(result.flow.assertedHostname == "asserted.example")
        #expect(result.flow.loginSessionID == result.principal.sessionID)
        let service = try PolicyCoordinator(policy: Policy(rules: []))
        guard case .pending(let prompt) = try await service.evaluate(result.flow, principal: result.principal) else {
            Issue.record("Unmatched trusted flow should ask")
            return
        }
        let decision = try await service.respond(token: prompt.token, action: .deny, principal: result.principal)
        #expect(decision.action == .deny)
    }

    @Test("missing invalid tokens and non numeric endpoints rejected")
    func missingInvalidTokensAndNonNumericEndpointsRejected() throws {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        func input(_ token: Data, _ host: String) -> AuditFlowInput {
            AuditFlowInput(
                id: "test", sourceAppAuditToken: token, direction: .outgoing, transport: .udp, remoteAddress: host,
                timestamp: Date(timeIntervalSince1970: 1_800_000_000))
        }
        #expect(throws: FlowResolutionError.missingAppAuditToken) { try TrustedFlowResolver.ownProcess.resolve(input(Data(), "192.0.2.1")) }
        #expect(throws: (any Error).self) { try TrustedFlowResolver.ownProcess.resolve(input(Data([1, 2]), "192.0.2.1")) }
        #expect(throws: FlowResolutionError.invalidRemoteAddress) { try TrustedFlowResolver.ownProcess.resolve(input(token, "untrusted.example")) }
    }
}
