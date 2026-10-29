import AuditTokenSupport
import Foundation
import PortsTestSupport
import ProcessIdentityTestSupport
import Security
import XCTest

@testable import ProcessIdentityBoundary

/// The contract suites run against the live Security adapter on the test process's own audit token and against the fake, so the
/// fake cannot drift from Security. The same fake then scripts the processes a real run cannot produce (TST-IDN-02).
final class CodeSigningContractTests: XCTestCase {
    private func ownToken() throws -> Data { try AuditProcessIdentity.currentProcessAuditToken() }

    func testTheLiveSecurityAdapterMeetsTheCodeSigningContract() throws {
        XCTAssertNoThrow(try CodeSigningContract.verify(SecurityCodeSigning(), auditToken: try ownToken()))
    }

    func testTheFakeMeetsTheCodeSigningContractForEveryKindOfCode() throws {
        let token = try ownToken()
        let kinds: [FakeCode] = [
            .apple(identifier: "com.apple.fake"), .developer(identifier: "org.example.fake", team: "ABCDE12345"), .otherAnchor(identifier: "org.example.other"),
            .adHoc(identifier: "adhoc-fake"), .unsigned(path: "/fake/unsigned"), .apple(identifier: "com.apple.broken").failing(with: errSecCSSignatureFailed)
        ]
        for code in kinds {
            let fake = FakeCodeSigning()
            fake.register(code, auditToken: token)
            XCTAssertNoThrow(try CodeSigningContract.verify(fake, auditToken: token), "\(code.identifier ?? "unsigned")")
        }
    }

    func testTheResolverOverTheLiveAdapterMeetsTheResolvingContract() throws {
        let resolver = ProcessIdentityResolver(inspector: SecurityCodeSigning(), clock: ManualClock())
        XCTAssertNoThrow(try ProcessIdentityResolvingContract.verify(resolver, auditToken: try ownToken()))
        XCTAssertNoThrow(try ProcessIdentityResolvingContract.verify(ProcessIdentityResolver.live, auditToken: try ownToken()))
    }

    func testTheResolverOverTheFakeMeetsTheResolvingContract() throws {
        let token = try ownToken()
        let fake = FakeCodeSigning()
        fake.register(.developer(identifier: "org.example.fake", team: "ABCDE12345"), auditToken: token)
        XCTAssertNoThrow(try ProcessIdentityResolvingContract.verify(ProcessIdentityResolver(inspector: fake, clock: ManualClock()), auditToken: token))
    }

    func testTheStaticEntryPointsForwardToTheLiveDefault() throws {
        let token = try ownToken()
        let viaStatic = try AuditProcessIdentity.resolveTrustedAuditToken(token)
        let viaLive = try ProcessIdentityResolver.live.resolve(auditToken: token)
        XCTAssertEqual(viaStatic.subject, viaLive.subject)
        XCTAssertEqual(viaStatic.codeDirectoryHash, viaLive.codeDirectoryHash)
        XCTAssertTrue(CodeSignatureChecker.isWellFormedRequirement("anchor apple"))
        XCTAssertFalse(CodeSignatureChecker.isWellFormedRequirement("((("))
    }
}

/// TST-IDN-02: the outcomes that decide a connection's process, reached with a scripted inspector instead of compiled and launched binaries.
final class ScriptedProcessIdentityTests: XCTestCase {
    private let token = AuditTokenFixtures.synthetic(pid: 4242)
    private let fake = FakeCodeSigning()
    private let clock = ManualClock()

    private var resolver: ProcessIdentityResolver { ProcessIdentityResolver(inspector: fake, clock: clock) }
    private var checker: CodeSignatureChecker { CodeSignatureChecker(inspector: fake, clock: clock) }

    // MARK: invalid, indeterminate, other anchor

    func testAnInvalidSignatureIsInvalidAndItsMetadataIsNeverValidated() throws {
        fake.register(.developer(identifier: "org.example.tampered", team: "ABCDE12345").failing(with: errSecCSSignatureFailed), auditToken: token)
        let identity = try resolver.resolve(auditToken: token)
        XCTAssertEqual(identity.signature.validity, .invalid)
        XCTAssertEqual(identity.signature.validationStatus, errSecCSSignatureFailed)
        XCTAssertFalse(identity.signature.metadataValidatedAgainstRunningCode)
        XCTAssertTrue(identity.limitations.contains { $0.contains("must not satisfy a signature-based allow rule") })
        let report = try checker.inspect(auditToken: token)
        XCTAssertEqual(report.running.kind, .invalid)
        XCTAssertEqual(report.runningValidity, .invalid)
        XCTAssertFalse(report.runningMetadataValidated)
        XCTAssertFalse(
            try checker.evaluate(requirement: "identifier \"org.example.tampered\"", auditToken: token).isSatisfied, "a modified process satisfies nothing")
    }

    func testAnUnclassifiedStatusIsUnknownNeverUnsigned() throws {
        for status in [errSecCSNoSuchCode, errSecCSInfoPlistFailed, errSecInternalComponent, 123_456] {
            let fake = FakeCodeSigning()
            fake.register(.apple(identifier: "com.apple.odd").failing(with: status), auditToken: token)
            let identity = try ProcessIdentityResolver(inspector: fake, clock: clock).resolve(auditToken: token)
            XCTAssertEqual(identity.signature.validity, .unknown, "\(status)")
            XCTAssertFalse(identity.signature.metadataValidatedAgainstRunningCode, "\(status)")
            let report = try CodeSignatureChecker(inspector: fake, clock: clock).inspect(auditToken: token)
            XCTAssertEqual(report.running.kind, .unknown, "\(status): nothing is known, so not 'unsigned' and not valid")
            XCTAssertEqual(report.runningValidity, .unknown, "\(status)")
        }
    }

    func testEachAnchorIsClassifiedAsItsOwnKind() throws {
        let expected: [(FakeCode, SignatureKind, String?)] = [
            (.apple(identifier: "com.apple.fake"), .apple, nil), (.developer(identifier: "org.example.dev", team: "ABCDE12345"), .developer, "ABCDE12345"),
            (.otherAnchor(identifier: "org.example.self"), .otherAnchor, nil), (.adHoc(identifier: "adhoc"), .adHoc, nil)
        ]
        for (code, kind, team) in expected {
            let fake = FakeCodeSigning()
            fake.register(code, auditToken: token)
            let report = try CodeSignatureChecker(inspector: fake, clock: clock).inspect(auditToken: token)
            XCTAssertEqual(report.running.kind, kind, code.identifier ?? "")
            XCTAssertEqual(report.running.teamIdentifier, team, code.identifier ?? "")
            XCTAssertEqual(report.runningValidity, .valid)
            XCTAssertTrue(report.runningMetadataValidated)
            XCTAssertEqual(report.onDisk?.facts.kind, kind, "the file on disk is classified by the same table")
        }
    }

    func testAnotherAnchorDoesNotSatisfyAnAppleOrDeveloperRequirement() throws {
        fake.register(.otherAnchor(identifier: "org.example.self"), auditToken: token)
        XCTAssertEqual(try checker.evaluate(requirement: "anchor apple", auditToken: token), .unsatisfied(status: errSecCSReqFailed))
        XCTAssertEqual(try checker.evaluate(requirement: "anchor apple generic", auditToken: token), .unsatisfied(status: errSecCSReqFailed))
        XCTAssertEqual(try checker.evaluate(requirement: "identifier \"org.example.self\"", auditToken: token), .satisfied)
        XCTAssertFalse(checker.isAppleProgram(auditToken: token))
    }

    // MARK: failed lookup, process that exits mid-check

    func testAFailedLookupThrowsEverywhereAndNeverFabricatesAnIdentity() throws {
        fake.register(.apple(identifier: "com.apple.fake"), auditToken: token)
        fake.failLookup(auditToken: token, with: 100_002)
        XCTAssertThrowsError(try resolver.resolve(auditToken: token)) { XCTAssertEqual($0 as? IdentityResolutionError, .guestLookupFailed(100_002)) }
        XCTAssertThrowsError(try checker.inspect(auditToken: token)) { XCTAssertEqual($0 as? IdentityResolutionError, .guestLookupFailed(100_002)) }
        XCTAssertThrowsError(try checker.evaluate(requirement: "anchor apple", auditToken: token))
        XCTAssertFalse(checker.isAppleProgram(auditToken: token), "an unknown program is never taken for Apple's")
    }

    func testAProcessThatExitsBetweenTheChecksIsUnknownAndNotValidated() throws {
        fake.register(.apple(identifier: "com.apple.fake").failing(afterChecks: 1, with: errSecCSNoSuchCode), auditToken: token)
        let identity = try resolver.resolve(auditToken: token)
        XCTAssertEqual(identity.signature.validationStatus, errSecCSNoSuchCode, "the second check decides when the first passed")
        XCTAssertEqual(identity.signature.validity, .unknown)
        XCTAssertFalse(identity.signature.metadataValidatedAgainstRunningCode)
        let report = try CodeSignatureChecker(inspector: fake, clock: clock).inspect(auditToken: token)
        XCTAssertEqual(report.running.kind, .unknown)
        XCTAssertFalse(report.runningMetadataValidated)
    }

    func testARequirementCheckInterruptedByAnExitIsIndeterminateAndNotRemembered() throws {
        fake.register(.apple(identifier: "com.apple.fake").failing(afterChecks: 1, with: errSecCSNoSuchCode), auditToken: token)
        let checker = self.checker
        XCTAssertEqual(try checker.evaluate(requirement: "anchor apple", auditToken: token), .indeterminate(status: errSecCSNoSuchCode))
        XCTAssertEqual(checker.cacheStatistics.requirementEntries, 0, "an indeterminate answer says nothing durable")
        XCTAssertFalse(checker.isAppleProgram(auditToken: token), "a process that exits mid-check is not taken for Apple's")
    }

    // MARK: path, clock, tokens

    func testTheKernelPathFillsInWhenSecurityHasNone() throws {
        var code = FakeCode.adHoc(identifier: "hidden")
        code.executablePath = nil
        code.kernelPath = "/Users/someone/Documents/hidden"
        fake.register(code, auditToken: token)
        let identity = try resolver.resolve(auditToken: token)
        XCTAssertEqual(identity.executablePath, "/Users/someone/Documents/hidden")
        XCTAssertTrue(identity.limitations.contains { $0.contains("came from the kernel") })
        code.kernelPath = nil
        let other = AuditTokenFixtures.synthetic(pid: 4243)
        fake.register(code, auditToken: other)
        let none = try resolver.resolve(auditToken: other)
        XCTAssertNil(none.executablePath, "no pid-based lookup is substituted")
        XCTAssertTrue(none.limitations.contains { $0.contains("Neither Security nor the kernel") })
    }

    func testTheResolutionTimeComesFromTheInjectedClock() throws {
        fake.register(.apple(identifier: "com.apple.fake"), auditToken: token)
        XCTAssertEqual(try resolver.resolve(auditToken: token).resolvedAt, clock.now())
        clock.advance(by: 90)
        XCTAssertEqual(try resolver.resolve(auditToken: token).resolvedAt, clock.now())
    }

    func testTheFullTokenIsLookedUpAndAStalePidVersionDoesNotFallBackToThePid() throws {
        fake.register(.apple(identifier: "com.apple.fake"), auditToken: token)
        _ = try resolver.resolve(auditToken: token)
        XCTAssertEqual(fake.lookedUpTokens, [token])
        let stale = AuditTokenFixtures.synthetic(pid: 4242, pidVersion: 2)
        XCTAssertThrowsError(try resolver.resolve(auditToken: stale)) { error in
            guard case IdentityResolutionError.guestLookupFailed = error else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(fake.lookedUpTokens, [token, stale], "the stale token was looked up as it is")
    }

    func testBothResolversUseOneStatusTable() throws {
        let statuses: [OSStatus] = [
            errSecSuccess, errSecCSUnsigned, errSecCSSignatureFailed, errSecCSSignatureInvalid, errSecCSBadObjectFormat, errSecCSNoSuchCode, 123_456
        ]
        for status in statuses {
            let fake = FakeCodeSigning()
            fake.register(.otherAnchor(identifier: "org.example.table").failing(with: status), auditToken: token)
            let identity = try ProcessIdentityResolver(inspector: fake, clock: clock).resolve(auditToken: token)
            let report = try CodeSignatureChecker(inspector: fake, clock: clock).inspect(auditToken: token)
            XCTAssertEqual(identity.signature.validity, DynamicSignatureValidity(securityStatus: status), "\(status)")
            XCTAssertEqual(report.runningValidity, identity.signature.validity, "\(status): the resolver and the checker agree")
            XCTAssertEqual(report.runningValidationStatus, identity.signature.validationStatus, "\(status)")
        }
    }

    // MARK: files and requirements

    func testRequirementsAreCheckedAgainstTheFileOnDiskAndMalformedTextIsRefused() throws {
        fake.register(disk: .developer(identifier: "org.example.app", team: "ABCDE12345"), atPath: "/Apps/Example.app")
        fake.register(disk: .unsigned(path: "/Apps/Plain"), atPath: "/Apps/Plain")
        let checker = self.checker
        XCTAssertEqual(checker.evaluate(requirement: "identifier \"org.example.app\" and anchor apple generic", path: "/Apps/Example.app"), .satisfied)
        XCTAssertEqual(
            checker.evaluate(requirement: "certificate leaf[subject.OU] = \"OTHERTEAM1\"", path: "/Apps/Example.app"), .unsatisfied(status: errSecCSReqFailed))
        XCTAssertEqual(checker.evaluate(requirement: "anchor apple", path: "/Apps/Plain"), .unsatisfied(status: errSecCSUnsigned))
        XCTAssertEqual(checker.evaluate(requirement: "(((", path: "/Apps/Example.app"), .malformedRequirement(status: errSecCSReqInvalid))
        XCTAssertEqual(checker.evaluate(requirement: "anchor apple", path: "/Apps/Missing.app"), .indeterminate(status: errSecCSNoSuchCode))
        XCTAssertEqual(try checker.inspect(path: "/Apps/Example.app").facts.kind, .developer)
        XCTAssertEqual(try checker.inspect(path: "/Apps/Plain").facts.kind, .unsigned)
        XCTAssertThrowsError(try checker.inspect(path: "/Apps/Missing.app"))
    }

    func testTheCacheUsesTheInjectedClock() throws {
        fake.register(disk: .apple(identifier: "com.apple.fake"), atPath: "/Apps/Fake")
        let checker = CodeSignatureChecker(inspector: fake, timeToLive: 60, clock: clock)
        XCTAssertEqual(checker.evaluate(requirement: "anchor apple", path: "/Apps/Fake"), .satisfied)
        XCTAssertEqual(checker.evaluate(requirement: "anchor apple", path: "/Apps/Fake"), .satisfied)
        XCTAssertEqual(checker.cacheStatistics.hits, 1)
        clock.advance(by: 61)
        XCTAssertEqual(checker.evaluate(requirement: "anchor apple", path: "/Apps/Fake"), .satisfied)
        XCTAssertEqual(checker.cacheStatistics.hits, 1, "an entry older than the time to live is recomputed")
    }

    func testAnApplePlatformBinaryIsAppleEvenWithoutTheAnchor() throws {
        var code = FakeCode.apple(identifier: "com.apple.platform")
        code.anchor = .none
        code.dynamicStatus = 0x0400_0000  // CS_PLATFORM_BINARY
        fake.register(code, auditToken: token)
        XCTAssertTrue(checker.isAppleProgram(auditToken: token))
        code.dynamicStatus = 0
        let other = AuditTokenFixtures.synthetic(pid: 4243)
        fake.register(code, auditToken: other)
        XCTAssertFalse(checker.isAppleProgram(auditToken: other))
    }

    // MARK: responsible process

    func testTheLiveResponsibleEnvironmentResolvesThroughTheInjectedResolver() throws {
        struct Failing: ProcessIdentityResolving {
            func resolve(auditToken: Data) throws(IdentityResolutionError) -> ResolvedProcessIdentity { throw .guestLookupFailed(7) }
        }
        let own = try AuditProcessIdentity.currentProcessAuditToken()
        XCTAssertNil(ResponsibleProcess.Environment.kernel(resolver: Failing()).resolve(own))
        let resolved = ResponsibleProcess.Environment.kernel(resolver: ProcessIdentityResolver(inspector: fake, clock: clock))
        fake.register(.apple(identifier: "com.apple.fake"), auditToken: own)
        XCTAssertEqual(resolved.resolve(own)?.codeIdentifier, "com.apple.fake")
    }
}
