import Foundation
import ProcessIdentityTestSupport
import Security
import XCTest

@testable import ProcessIdentityBoundary

/// The one inspector the resolver and the checker share (SRP-IDN-01): the checks it runs, the facts it reads and its tables.
final class CodeIdentityInspectorTests: XCTestCase {
    private let token = AuditTokenFixtures.synthetic(pid: 4242)
    private let fake = FakeCodeSigning()
    private var inspector: CodeIdentityInspector { CodeIdentityInspector(signing: fake) }

    func testAValidProcessYieldsItsFactsAndKind() throws {
        fake.register(.developer(identifier: "org.example.app", team: "ABCDE12345"), auditToken: token)
        let facts = try inspector.inspect(auditToken: token)
        XCTAssertEqual(facts.subject.pid, 4242)
        XCTAssertEqual(facts.validity, .valid)
        XCTAssertTrue(facts.metadataValidated)
        XCTAssertEqual(facts.information.identifier, "org.example.app")
        XCTAssertEqual(facts.information.teamIdentifier, "ABCDE12345")
        XCTAssertEqual(facts.kind(), .developer)
        XCTAssertEqual(facts.identity(designatedRequirement: "identifier \"org.example.app\"").designatedRequirement, "identifier \"org.example.app\"")
    }

    func testTheProcessIsValidatedBeforeAndAfterTheMetadataIsRead() throws {
        fake.register(.developer(identifier: "org.example.app", team: "ABCDE12345").failing(afterChecks: 1, with: errSecCSNoSuchCode), auditToken: token)
        let facts = try inspector.inspect(auditToken: token)
        XCTAssertEqual(facts.validationStatus, errSecCSNoSuchCode, "a process that exits while its metadata is read is not valid")
        XCTAssertFalse(facts.metadataValidated)
        XCTAssertEqual(facts.validity, .unknown)
        XCTAssertEqual(facts.kind(), .unknown)
    }

    func testTheFirstFailingStatusIsTheOneReported() throws {
        var code = FakeCode.developer(identifier: "org.example.app", team: "ABCDE12345")
        code.validity = [errSecCSSignatureFailed, errSecCSNoSuchCode]
        fake.register(code, auditToken: token)
        XCTAssertEqual(try inspector.inspect(auditToken: token).validationStatus, errSecCSSignatureFailed)
    }

    func testMalformedTokensAndFailedLookupsThrow() throws {
        XCTAssertThrowsError(try inspector.inspect(auditToken: Data(count: 3))) {
            guard case IdentityResolutionError.invalidTokenLength = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertThrowsError(try inspector.inspect(auditToken: token)) {
            XCTAssertEqual($0 as? IdentityResolutionError, .guestLookupFailed(FakeCodeSigning.noSuchCode))
        }
    }

    func testTheKernelPathIsUsedOnlyWhenSecurityHasNone() throws {
        var hidden = FakeCode.developer(identifier: "org.example.hidden", team: "ABCDE12345")
        hidden.executablePath = nil
        hidden.kernelPath = "/Users/example/Documents/Hidden"
        fake.register(hidden, auditToken: token)
        let facts = try inspector.inspect(auditToken: token)
        XCTAssertNil(facts.securityPath)
        let resolved = facts.executablePath()
        XCTAssertEqual(resolved.path, "/Users/example/Documents/Hidden")
        XCTAssertTrue(resolved.fromKernel)
        let other = AuditTokenFixtures.synthetic(pid: 4243)
        var readable = FakeCode.developer(identifier: "org.example.readable", team: "ABCDE12345")
        readable.kernelPath = "/elsewhere"
        fake.register(readable, auditToken: other)
        let direct = try inspector.inspect(auditToken: other).executablePath()
        XCTAssertEqual(direct.path, "/fake/org.example.readable")
        XCTAssertFalse(direct.fromKernel)
    }

    func testTheRequirementOutcomeTableIsOneTable() {
        XCTAssertEqual(RequirementOutcome(securityStatus: errSecSuccess), .satisfied)
        for status in [errSecCSReqFailed, errSecCSUnsigned, errSecCSSignatureFailed, errSecCSBadResource, errSecCSBadObjectFormat] {
            XCTAssertEqual(RequirementOutcome(securityStatus: status), .unsatisfied(status: status))
        }
        for status in [errSecCSNoSuchCode, errSecCSInfoPlistFailed, 123_456] {
            XCTAssertEqual(RequirementOutcome(securityStatus: status), .indeterminate(status: status))
        }
    }

    func testEvaluateHandsTheRequirementCheckToTheCallersMemoizer() throws {
        fake.register(.developer(identifier: "org.example.app", team: "ABCDE12345"), auditToken: token)
        var computed = 0
        let outcomes = try (0..<2).map { _ in
            try inspector.evaluate(requirement: "identifier \"org.example.app\"", auditToken: token) { _, _, compute in
                computed += 1
                return compute()
            }
        }
        XCTAssertEqual(outcomes, [.satisfied, .satisfied])
        XCTAssertEqual(computed, 2, "the memoizer decides whether to compute; the inspector keeps no cache")
    }

    func testIsAppleProgramFailsClosed() throws {
        fake.register(.apple(identifier: "com.apple.fake"), auditToken: token)
        XCTAssertTrue(inspector.isAppleProgram(auditToken: token))
        fake.register(.apple(identifier: "com.apple.fake").failing(afterChecks: 1, with: errSecCSNoSuchCode), auditToken: token)
        XCTAssertFalse(inspector.isAppleProgram(auditToken: token))
        XCTAssertFalse(inspector.isAppleProgram(auditToken: AuditTokenFixtures.synthetic(pid: 9)), "an unknown process is not Apple's")
    }
}
