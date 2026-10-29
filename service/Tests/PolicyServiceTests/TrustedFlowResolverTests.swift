import XCTest
import PolicyCore
import PortsTestSupport
import ProcessIdentityBoundary
import ProcessIdentityTestSupport
import Security
@testable import PolicyService
import PolicyWire

final class TrustedFlowResolverTests: XCTestCase, @unchecked Sendable {
    func testRealAuditIdentityCanEnterCoordinatorWithoutPromotingAssertions() async throws {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let input = AuditFlowInput(
            id: "real-token-synthetic-flow", sourceAppAuditToken: token, sourceProcessAuditToken: token, direction: .outgoing, transport: .tcp,
            remoteAddress: "2001:0db8::1", remotePort: 443, assertedHostname: "asserted.example", timestamp: Date(timeIntervalSince1970: 1_800_000_000))
        let result = try TrustedFlowResolver.ownProcess.resolve(input)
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
            AuditFlowInput(
                id: "test", sourceAppAuditToken: token, direction: .outgoing, transport: .udp, remoteAddress: host,
                timestamp: Date(timeIntervalSince1970: 1_800_000_000))
        }
        XCTAssertThrowsError(try TrustedFlowResolver.ownProcess.resolve(input(Data(), "192.0.2.1"))) {
            XCTAssertEqual($0 as? FlowResolutionError, .missingAppAuditToken)
        }
        XCTAssertThrowsError(try TrustedFlowResolver.ownProcess.resolve(input(Data([1, 2]), "192.0.2.1")))
        XCTAssertThrowsError(try TrustedFlowResolver.ownProcess.resolve(input(token, "untrusted.example"))) {
            XCTAssertEqual($0 as? FlowResolutionError, .invalidRemoteAddress)
        }
    }

    // MARK: scripted processes (FakeCodeSigning)

    private func resolver(_ signing: FakeCodeSigning) -> TrustedFlowResolver {
        TrustedFlowResolver(identity: ProcessIdentityResolver(inspector: signing, clock: ManualClock()), responsible: .disabled)
    }
    private func flow(_ token: Data, helper: Data? = nil) -> AuditFlowInput {
        AuditFlowInput(
            id: "scripted", sourceAppAuditToken: token, sourceProcessAuditToken: helper, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.1",
            timestamp: Date(timeIntervalSince1970: 1_800_000_000))
    }

    /// Only a signature validated against the running code may give a flow its code and team identifiers; every other state the port can
    /// report (invalid, unsigned, other anchor, a process that exits between two checks, unreadable metadata) keeps the path alone.
    func testOnlyAValidatedSignatureNamesTheProgram() throws {
        let signing = FakeCodeSigning()
        let developer = FakeCode.developer(identifier: "org.example.app", team: "TEAM123456")
        var unreadable = developer
        unreadable.metadataStatus = errSecCSUnsigned
        let cases: [(String, FakeCode, Bool)] = [
            ("developer", developer, true),
            ("other anchor", .otherAnchor(identifier: "org.example.self-signed"), true),
            ("invalid", developer.failing(with: errSecCSSignatureFailed), false),
            ("unsigned", .unsigned(path: "/usr/local/bin/tool"), false),
            ("exits mid-check", developer.failing(afterChecks: 1, with: errSecCSNoSuchCode), false),
            ("unreadable metadata", unreadable, false)
        ]
        for (index, (name, code, named)) in cases.enumerated() {
            let token = AuditTokenFixtures.synthetic(pid: Int32(500 + index))
            signing.register(code, auditToken: token)
            let result = try resolver(signing).resolve(flow(token))
            XCTAssertEqual(result.flow.process.path, code.executablePath, name)
            XCTAssertEqual(result.flow.process.codeIdentifier, named ? code.identifier : nil, name)
            XCTAssertEqual(result.flow.process.teamIdentifier, named ? code.teamIdentifier : nil, name)
            XCTAssertNil(result.flow.process.signatureTrusted, name)
            XCTAssertEqual(result.flow.process.instanceID, "audit-token:" + token.base64EncodedString(), name)
        }
    }

    func testAProcessThePortCannotFindOrWithoutAPathIsNoFlow() throws {
        let signing = FakeCodeSigning()
        let gone = AuditTokenFixtures.synthetic(pid: 600)
        XCTAssertThrowsError(try resolver(signing).resolve(flow(gone))) {
            XCTAssertEqual($0 as? IdentityResolutionError, .guestLookupFailed(FakeCodeSigning.noSuchCode))
        }
        let refused = AuditTokenFixtures.synthetic(pid: 601)
        signing.failLookup(auditToken: refused, with: errSecCSInvalidAttributeValues)
        XCTAssertThrowsError(try resolver(signing).resolve(flow(refused))) {
            XCTAssertEqual($0 as? IdentityResolutionError, .guestLookupFailed(errSecCSInvalidAttributeValues))
        }
        // Neither Security nor the kernel names the executable: there is no path to decide by.
        var nameless = FakeCode.developer(identifier: "org.example.app", team: "TEAM123456")
        nameless.executablePath = nil
        let token = AuditTokenFixtures.synthetic(pid: 602)
        signing.register(nameless, auditToken: token)
        XCTAssertThrowsError(try resolver(signing).resolve(flow(token))) { XCTAssertEqual($0 as? FlowResolutionError, .missingExecutablePath) }
    }

    /// A distinct helper token from the kernel is resolved through the same port; a responsible app is promoted only when the injected
    /// lookup offers one.
    func testHelperAndResponsibleComeFromTheInjectedPorts() throws {
        let signing = FakeCodeSigning()
        let app = AuditTokenFixtures.synthetic(pid: 700)
        let helper = AuditTokenFixtures.synthetic(pid: 701)
        signing.register(.developer(identifier: "org.example.app", team: "TEAM123456"), auditToken: app)
        signing.register(.apple(identifier: "com.apple.WebKit.Networking"), auditToken: helper)
        let both = try resolver(signing).resolve(flow(app, helper: helper))
        XCTAssertEqual(both.flow.process.codeIdentifier, "org.example.app")
        XCTAssertEqual(both.flow.helper?.codeIdentifier, "com.apple.WebKit.Networking")
        let identity = ProcessIdentityResolver(inspector: signing, clock: ManualClock())
        let promoted = try TrustedFlowResolver(
            identity: identity, responsible: ResponsibleAttribution { _ in try? identity.resolve(auditToken: app) }
        ).resolve(flow(helper))
        XCTAssertEqual(promoted.flow.process.codeIdentifier, "org.example.app", "the responsible app is the primary program")
        XCTAssertEqual(promoted.flow.helper?.codeIdentifier, "com.apple.WebKit.Networking", "the socket owner is its helper")
        XCTAssertEqual(promoted.principal.userID, both.flow.userID)
    }

    /// The liveness check and the Apple-program check read the same port.
    func testLivenessAndAppleChecksAnswerFromThePort() throws {
        let signing = FakeCodeSigning()
        let apple = AuditTokenFixtures.synthetic(pid: 800)
        let other = AuditTokenFixtures.synthetic(pid: 801)
        signing.register(.apple(identifier: "com.apple.curl"), auditToken: apple)
        signing.register(.developer(identifier: "org.example.app", team: "TEAM123456"), auditToken: other)
        let liveness = AuditTokenLiveness(codeSigning: signing)
        XCTAssertEqual(liveness.isAlive(instanceID: InstanceToken.instanceID(apple)), true)
        XCTAssertEqual(liveness.isAlive(instanceID: InstanceToken.instanceID(AuditTokenFixtures.synthetic(pid: 802))), false, "no such code: ended")
        let refused = AuditTokenFixtures.synthetic(pid: 803)
        signing.failLookup(auditToken: refused, with: errSecCSInvalidAttributeValues)
        XCTAssertNil(liveness.isAlive(instanceID: InstanceToken.instanceID(refused)), "any other failure is unknown")
        XCTAssertNil(liveness.isAlive(instanceID: "audit-token:not-a-token"))
        let verifier = AuditTokenAppleVerifier(checker: CodeSignatureChecker(inspector: signing, clock: ManualClock()), clock: ManualClock())
        XCTAssertTrue(verifier.isAppleProgram(instanceID: InstanceToken.instanceID(apple)))
        XCTAssertFalse(verifier.isAppleProgram(instanceID: InstanceToken.instanceID(other)))
    }
}
