import Foundation
import ProcessIdentityTestSupport
import Security
import Testing

@testable import ProcessIdentityBoundary

/// The one inspector the resolver and the checker share (SRP-IDN-01): the checks it runs and the facts it reads.
struct CodeIdentityInspectorTests {
    private let token = AuditTokenFixtures.synthetic(pid: 4242)
    private let fake = FakeCodeSigning()
    private var inspector: CodeIdentityInspector { CodeIdentityInspector(signing: fake) }

    @Test("a valid process yields its facts and kind")
    func validProcessYieldsItsFactsAndKind() throws {
        fake.register(.developer(identifier: "org.example.app", team: "ABCDE12345"), auditToken: token)
        let facts = try inspector.inspect(auditToken: token)
        #expect(facts.subject.pid == 4242)
        #expect(facts.validity == .valid)
        #expect(facts.metadataValidated)
        #expect(facts.information.identifier == "org.example.app")
        #expect(facts.information.teamIdentifier == "ABCDE12345")
        #expect(facts.kind() == .developer)
        #expect(
            facts.identity(designatedRequirement: "identifier \"org.example.app\"").designatedRequirement == "identifier \"org.example.app\"")
    }

    @Test("the process is validated before and after its metadata is read")
    func processIsValidatedBeforeAndAfterTheMetadataIsRead() throws {
        fake.register(
            .developer(identifier: "org.example.app", team: "ABCDE12345").failing(afterChecks: 1, with: errSecCSNoSuchCode), auditToken: token)
        let facts = try inspector.inspect(auditToken: token)
        #expect(facts.validationStatus == errSecCSNoSuchCode, "a process that exits while its metadata is read is not valid")
        #expect(!facts.metadataValidated)
        #expect(facts.validity == .unknown)
        #expect(facts.kind() == .unknown)
    }

    @Test("the first failing status is the one reported")
    func firstFailingStatusIsTheOneReported() throws {
        var code = FakeCode.developer(identifier: "org.example.app", team: "ABCDE12345")
        code.validity = [errSecCSSignatureFailed, errSecCSNoSuchCode]
        fake.register(code, auditToken: token)
        #expect(try inspector.inspect(auditToken: token).validationStatus == errSecCSSignatureFailed)
    }

    @Test("a token of the wrong length throws")
    func malformedTokenThrows() {
        let error = #expect(throws: IdentityResolutionError.self) { try inspector.inspect(auditToken: Data(count: 3)) }
        guard case .invalidTokenLength = error else {
            Issue.record("\(String(describing: error))")
            return
        }
    }

    @Test("a failed lookup throws")
    func failedLookupThrows() {
        #expect(throws: IdentityResolutionError.guestLookupFailed(FakeCodeSigning.noSuchCode)) { try inspector.inspect(auditToken: token) }
    }

    @Test("the kernel's path is used only when Security has none")
    func kernelPathIsUsedOnlyWhenSecurityHasNone() throws {
        var hidden = FakeCode.developer(identifier: "org.example.hidden", team: "ABCDE12345")
        hidden.executablePath = nil
        hidden.kernelPath = "/Users/example/Documents/Hidden"
        fake.register(hidden, auditToken: token)
        let facts = try inspector.inspect(auditToken: token)
        #expect(facts.securityPath == nil)
        let resolved = facts.executablePath()
        #expect(resolved.path == "/Users/example/Documents/Hidden")
        #expect(resolved.fromKernel)
        let other = AuditTokenFixtures.synthetic(pid: 4243)
        var readable = FakeCode.developer(identifier: "org.example.readable", team: "ABCDE12345")
        readable.kernelPath = "/elsewhere"
        fake.register(readable, auditToken: other)
        let direct = try inspector.inspect(auditToken: other).executablePath()
        #expect(direct.path == "/fake/org.example.readable")
        #expect(!direct.fromKernel)
    }

    @Test("evaluating hands the requirement check to the caller's memoizer")
    func evaluateHandsTheRequirementCheckToTheCallersMemoizer() throws {
        fake.register(.developer(identifier: "org.example.app", team: "ABCDE12345"), auditToken: token)
        var computed = 0
        let outcomes = try (0..<2).map { _ in
            try inspector.evaluate(requirement: "identifier \"org.example.app\"", auditToken: token) { _, _, compute in
                computed += 1
                return compute()
            }
        }
        #expect(outcomes == [.satisfied, .satisfied])
        #expect(computed == 2, "the memoizer decides whether to compute; the inspector keeps no cache")
    }

    @Test("is-Apple-program fails closed")
    func isAppleProgramFailsClosed() {
        fake.register(.apple(identifier: "com.apple.fake"), auditToken: token)
        #expect(inspector.isAppleProgram(auditToken: token))
        fake.register(.apple(identifier: "com.apple.fake").failing(afterChecks: 1, with: errSecCSNoSuchCode), auditToken: token)
        #expect(!inspector.isAppleProgram(auditToken: token))
        #expect(!inspector.isAppleProgram(auditToken: AuditTokenFixtures.synthetic(pid: 9)), "an unknown process is not Apple's")
    }
}
