import XCTest
import PolicyCore
import ProcessIdentityBoundary
@testable import PolicyService

final class TrustedFlowResolverTests: XCTestCase, @unchecked Sendable {
    override class func setUp() {
        super.setUp()
        ResponsibleAttribution.setLookupForTesting { _ in nil }
    }
    func testRealAuditIdentityCanEnterCoordinatorWithoutPromotingAssertions() async throws {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let input = AuditFlowInput(
            id: "real-token-synthetic-flow", sourceAppAuditToken: token, sourceProcessAuditToken: token, direction: .outgoing, transport: .tcp,
            remoteAddress: "2001:0db8::1", remotePort: 443, assertedHostname: "asserted.example")
        let result = try TrustedFlowResolver.resolve(input)
        XCTAssertEqual(result.flow.userID, getuid())
        XCTAssertEqual(result.flow.process.instanceID, result.primaryEvidence.subject.instanceID)
        XCTAssertEqual(result.flow.remoteAddress, "2001:db8::1")
        XCTAssertNil(result.flow.verifiedHostnames)
        XCTAssertNil(result.flow.process.signatureTrusted)
        XCTAssertNil(result.flow.helper)
        XCTAssertEqual(result.flow.assertedHostname, "asserted.example")
        XCTAssertEqual(result.flow.loginSessionID, result.principal.sessionID)
        let service = try PolicyCoordinator(policy: Policy(rules: []))
        guard case .pending(let prompt) = try await service.evaluate(result.flow, principal: result.principal) else {
            return XCTFail("Unmatched trusted flow should ask")
        }
        let decision = try await service.respond(token: prompt.token, action: .deny, principal: result.principal)
        XCTAssertEqual(decision.action, .deny)
    }
    func testMissingInvalidTokensAndNonNumericEndpointsRejected() throws {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        func input(_ token: Data, _ host: String) -> AuditFlowInput {
            AuditFlowInput(id: "test", sourceAppAuditToken: token, direction: .outgoing, transport: .udp, remoteAddress: host)
        }
        XCTAssertThrowsError(try TrustedFlowResolver.resolve(input(Data(), "192.0.2.1"))) { XCTAssertEqual($0 as? FlowResolutionError, .missingAppAuditToken) }
        XCTAssertThrowsError(try TrustedFlowResolver.resolve(input(Data([1, 2]), "192.0.2.1")))
        XCTAssertThrowsError(try TrustedFlowResolver.resolve(input(token, "untrusted.example"))) {
            XCTAssertEqual($0 as? FlowResolutionError, .invalidRemoteAddress)
        }
    }
}
