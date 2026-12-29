import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import ProcessIdentityBoundary
import ProcessIdentityTestSupport
import Security
import Testing

@testable import PolicyService

/// The flow resolver over scripted ports: code signing, responsibility, liveness and the Apple check.
struct TrustedFlowResolverTests {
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
    @Test("only a validated signature names the program")
    func onlyAValidatedSignatureNamesTheProgram() throws {
        let signing = FakeCodeSigning()
        let developer = FakeCode.developer(identifier: "org.example.app", team: "TEAM123456")
        var unreadable = developer
        unreadable.metadataStatus = errSecCSUnsigned
        let cases: [(String, FakeCode, Bool, Bool?)] = [
            ("developer", developer, true, true),
            ("other anchor", .otherAnchor(identifier: "org.example.self-signed"), true, false),
            ("invalid", developer.failing(with: errSecCSSignatureFailed), false, false),
            ("unsigned", .unsigned(path: "/usr/local/bin/tool"), false, false),
            ("exits mid-check", developer.failing(afterChecks: 1, with: errSecCSNoSuchCode), false, nil),
            ("unreadable metadata", unreadable, false, nil)
        ]
        for (index, (name, code, named, trusted)) in cases.enumerated() {
            let token = AuditTokenFixtures.synthetic(pid: Int32(500 + index))
            signing.register(code, auditToken: token)
            let result = try resolver(signing).resolve(flow(token))
            #expect(result.flow.process.path == code.executablePath, "\(name)")
            #expect(result.flow.process.codeIdentifier == (named ? code.identifier : nil), "\(name)")
            #expect(result.flow.process.teamIdentifier == (named ? code.teamIdentifier : nil), "\(name)")
            #expect(result.flow.process.signatureTrusted == trusted, "\(name)")
            #expect(result.flow.process.instanceID == ("audit-token:" + token.base64EncodedString()), "\(name)")
        }
    }

    /// The rule an alert stores for "allow, always" of an app with a developer team. The engine takes unknown trust for "ask again", so as
    /// long as the resolver left it unknown the same question came back with every connection.
    @Test("a lasting answer for a signed app settles its next connection, and not that of an impostor")
    func aLastingAnswerForASignedAppSettlesItsNextConnection() async throws {
        let signing = FakeCodeSigning()
        let app = FakeCode.developer(identifier: "org.example.app", team: "TEAM123456")
        var impostor = FakeCode.otherAnchor(identifier: "org.example.app")
        impostor.teamIdentifier = "TEAM123456"
        var rule = Rule(id: "always", action: .allow)
        rule.process = IdentityPattern(codeIdentifier: "org.example.app", teamIdentifier: "TEAM123456", requireTrustedSignature: true)
        let service = try PolicyCoordinator(policy: Policy(rules: [rule]))
        func answer(_ code: FakeCode, pid: Int32) async throws -> Evaluation {
            let token = AuditTokenFixtures.synthetic(pid: pid)
            signing.register(code, auditToken: token)
            let resolved = try resolver(signing).resolve(
                AuditFlowInput(
                    id: "flow-\(pid)", sourceAppAuditToken: token, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.1", remotePort: 443,
                    timestamp: Date(timeIntervalSince1970: 1_800_000_000)))
            return try await service.evaluate(resolved.flow, principal: resolved.principal)
        }
        guard case .decided(let decision) = try await answer(app, pid: 610) else {
            Issue.record("the stored answer was not used")
            return
        }
        #expect(decision.action == .allow && decision.ruleID == "always")
        for (pid, code) in [(611, impostor), (612, FakeCode.adHoc(identifier: "org.example.app"))] as [(Int32, FakeCode)] {
            guard case .pending = try await answer(code, pid: pid) else {
                Issue.record("a program without the developer's certificate used the app's rule")
                continue
            }
        }
    }

    @Test("a process the port cannot find or without a path is no flow")
    func aProcessThePortCannotFindOrWithoutAPathIsNoFlow() throws {
        let signing = FakeCodeSigning()
        let gone = AuditTokenFixtures.synthetic(pid: 600)
        #expect(throws: IdentityResolutionError.guestLookupFailed(FakeCodeSigning.noSuchCode)) { try resolver(signing).resolve(flow(gone)) }
        let refused = AuditTokenFixtures.synthetic(pid: 601)
        signing.failLookup(auditToken: refused, with: errSecCSInvalidAttributeValues)
        #expect(throws: IdentityResolutionError.guestLookupFailed(errSecCSInvalidAttributeValues)) { try resolver(signing).resolve(flow(refused)) }
        // Neither Security nor the kernel names the executable: there is no path to decide by.
        var nameless = FakeCode.developer(identifier: "org.example.app", team: "TEAM123456")
        nameless.executablePath = nil
        let token = AuditTokenFixtures.synthetic(pid: 602)
        signing.register(nameless, auditToken: token)
        #expect(throws: FlowResolutionError.missingExecutablePath) { try resolver(signing).resolve(flow(token)) }
    }

    /// A distinct helper token from the kernel is resolved through the same port; a responsible app is promoted only when the injected
    /// lookup offers one.
    @Test("helper and responsible come from the injected ports")
    func helperAndResponsibleComeFromTheInjectedPorts() throws {
        let signing = FakeCodeSigning()
        let app = AuditTokenFixtures.synthetic(pid: 700)
        let helper = AuditTokenFixtures.synthetic(pid: 701)
        signing.register(.developer(identifier: "org.example.app", team: "TEAM123456"), auditToken: app)
        signing.register(.apple(identifier: "com.apple.WebKit.Networking"), auditToken: helper)
        let both = try resolver(signing).resolve(flow(app, helper: helper))
        #expect(both.flow.process.codeIdentifier == "org.example.app")
        #expect(both.flow.helper?.codeIdentifier == "com.apple.WebKit.Networking")
        let identity = ProcessIdentityResolver(inspector: signing, clock: ManualClock())
        let promoted = try TrustedFlowResolver(
            identity: identity, responsible: ResponsibleAttribution { _ in try? identity.resolve(auditToken: app) }
        ).resolve(flow(helper))
        #expect(promoted.flow.process.codeIdentifier == "org.example.app", "the responsible app is the primary program")
        #expect(promoted.flow.helper?.codeIdentifier == "com.apple.WebKit.Networking", "the socket owner is its helper")
        #expect(promoted.principal.userID == both.flow.userID)
    }

    /// The liveness check and the Apple-program check read the same port.
    @Test("liveness and Apple checks answer from the port")
    func livenessAndAppleChecksAnswerFromThePort() throws {
        let signing = FakeCodeSigning()
        let apple = AuditTokenFixtures.synthetic(pid: 800)
        let other = AuditTokenFixtures.synthetic(pid: 801)
        signing.register(.apple(identifier: "com.apple.curl"), auditToken: apple)
        signing.register(.developer(identifier: "org.example.app", team: "TEAM123456"), auditToken: other)
        let liveness = AuditTokenLiveness(codeSigning: signing)
        #expect(liveness.isAlive(instanceID: InstanceToken.instanceID(apple)) == true)
        #expect(liveness.isAlive(instanceID: InstanceToken.instanceID(AuditTokenFixtures.synthetic(pid: 802))) == false, "no such code: ended")
        let refused = AuditTokenFixtures.synthetic(pid: 803)
        signing.failLookup(auditToken: refused, with: errSecCSInvalidAttributeValues)
        #expect(liveness.isAlive(instanceID: InstanceToken.instanceID(refused)) == nil, "any other failure is unknown")
        #expect(liveness.isAlive(instanceID: "audit-token:not-a-token") == nil)
        let verifier = AuditTokenAppleVerifier(checker: CodeSignatureChecker(inspector: signing, clock: ManualClock()), clock: ManualClock())
        #expect(verifier.isAppleProgram(instanceID: InstanceToken.instanceID(apple)))
        #expect(!(verifier.isAppleProgram(instanceID: InstanceToken.instanceID(other))))
    }
}
