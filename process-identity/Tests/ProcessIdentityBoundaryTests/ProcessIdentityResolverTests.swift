import Foundation
import PortsTestSupport
import ProcessIdentityTestSupport
import Security
import Testing

@testable import ProcessIdentityBoundary

/// TST-IDN-02: the outcomes that decide a connection's process, reached with a scripted inspector instead of compiled and launched
/// binaries. The live adapter runs the resolving contract in `SecurityCodeSigningIntegrationTests`.
struct ProcessIdentityResolverTests {
    private let token = AuditTokenFixtures.synthetic(pid: 4242)
    private let fake = FakeCodeSigning()
    private let clock = ManualClock()

    private var resolver: ProcessIdentityResolver { ProcessIdentityResolver(inspector: fake, clock: clock) }
    private var checker: CodeSignatureChecker { CodeSignatureChecker(inspector: fake, clock: clock) }

    @Test("the resolver over the fake meets the resolving contract")
    func resolverOverTheFakeMeetsTheResolvingContract() {
        fake.register(.developer(identifier: "org.example.fake", team: "ABCDE12345"), auditToken: token)
        #expect(throws: Never.self) { try ProcessIdentityResolvingContract.verify(resolver, auditToken: token) }
    }

    @Test("an invalid signature is invalid and its metadata is never validated")
    func invalidSignatureIsInvalidAndItsMetadataIsNeverValidated() throws {
        fake.register(.developer(identifier: "org.example.tampered", team: "ABCDE12345").failing(with: errSecCSSignatureFailed), auditToken: token)
        let identity = try resolver.resolve(auditToken: token)
        #expect(identity.signature.validity == .invalid)
        #expect(identity.signature.validationStatus == errSecCSSignatureFailed)
        #expect(!identity.signature.metadataValidatedAgainstRunningCode)
        #expect(identity.limitations.contains { $0.contains("must not satisfy a signature-based allow rule") })
        let report = try checker.inspect(auditToken: token)
        #expect(report.running.kind == .invalid)
        #expect(report.runningValidity == .invalid)
        #expect(!report.runningMetadataValidated)
        #expect(
            try !checker.evaluate(requirement: "identifier \"org.example.tampered\"", auditToken: token).isSatisfied,
            "a modified process satisfies nothing")
    }

    @Test(
        "an unclassified status is unknown, never unsigned",
        arguments: [errSecCSNoSuchCode, errSecCSInfoPlistFailed, errSecInternalComponent, 123_456])
    func unclassifiedStatusIsUnknownNeverUnsigned(status: OSStatus) throws {
        fake.register(.apple(identifier: "com.apple.odd").failing(with: status), auditToken: token)
        let identity = try resolver.resolve(auditToken: token)
        #expect(identity.signature.validity == .unknown, "\(status)")
        #expect(!identity.signature.metadataValidatedAgainstRunningCode, "\(status)")
        let report = try checker.inspect(auditToken: token)
        #expect(report.running.kind == .unknown, "\(status): nothing is known, so not 'unsigned' and not valid")
        #expect(report.runningValidity == .unknown, "\(status)")
    }

    @Test("trust says whether Apple issued the certificate, and stays open when the check could not be made")
    func trustSaysWhetherAppleIssuedTheCertificate() throws {
        let developer = FakeCode.developer(identifier: "org.example.app", team: "ABCDE12345")
        var claimed = FakeCode.otherAnchor(identifier: "org.example.app")
        claimed.teamIdentifier = "ABCDE12345"
        var unreadable = developer
        unreadable.metadataStatus = errSecInternalComponent
        let cases: [(String, FakeCode, DeveloperTrust)] = [
            ("developer", developer, .trusted), ("Apple", .apple(identifier: "com.apple.curl"), .trusted),
            ("own certificate claiming a team", claimed, .untrusted), ("ad hoc", .adHoc(identifier: "org.example.app"), .untrusted),
            ("unsigned", .unsigned(path: "/usr/local/bin/tool"), .untrusted), ("modified", developer.failing(with: errSecCSSignatureFailed), .untrusted),
            ("odd status", developer.failing(with: errSecInternalComponent), .notEvaluated),
            ("exits before the metadata is checked", developer.failing(afterChecks: 1, with: errSecCSNoSuchCode), .notEvaluated),
            ("exits before the certificate is checked", developer.failing(afterChecks: 2, with: errSecCSNoSuchCode), .notEvaluated),
            ("unreadable metadata", unreadable, .notEvaluated)
        ]
        for (index, (name, code, expected)) in cases.enumerated() {
            let token = AuditTokenFixtures.synthetic(pid: Int32(700 + index))
            fake.register(code, auditToken: token)
            #expect(try resolver.resolve(auditToken: token).signature.developerTrust == expected, "\(name)")
        }
    }

    @Test("a failed lookup throws everywhere and never fabricates an identity")
    func failedLookupThrowsEverywhereAndNeverFabricatesAnIdentity() {
        fake.register(.apple(identifier: "com.apple.fake"), auditToken: token)
        fake.failLookup(auditToken: token, with: 100_002)
        #expect(throws: IdentityResolutionError.guestLookupFailed(100_002)) { try resolver.resolve(auditToken: token) }
        #expect(throws: IdentityResolutionError.guestLookupFailed(100_002)) { try checker.inspect(auditToken: token) }
        #expect(throws: (any Error).self) { try checker.evaluate(requirement: "anchor apple", auditToken: token) }
        #expect(!checker.isAppleProgram(auditToken: token), "an unknown program is never taken for Apple's")
    }

    @Test("a process that exits between the checks is unknown and not validated")
    func processThatExitsBetweenTheChecksIsUnknownAndNotValidated() throws {
        fake.register(.apple(identifier: "com.apple.fake").failing(afterChecks: 1, with: errSecCSNoSuchCode), auditToken: token)
        let identity = try resolver.resolve(auditToken: token)
        #expect(identity.signature.validationStatus == errSecCSNoSuchCode, "the second check decides when the first passed")
        #expect(identity.signature.validity == .unknown)
        #expect(!identity.signature.metadataValidatedAgainstRunningCode)
        let report = try checker.inspect(auditToken: token)
        #expect(report.running.kind == .unknown)
        #expect(!report.runningMetadataValidated)
    }

    @Test("the kernel's path fills in when Security has none")
    func kernelPathFillsInWhenSecurityHasNone() throws {
        var code = FakeCode.adHoc(identifier: "hidden")
        code.executablePath = nil
        code.kernelPath = "/Users/someone/Documents/hidden"
        fake.register(code, auditToken: token)
        let identity = try resolver.resolve(auditToken: token)
        #expect(identity.executablePath == "/Users/someone/Documents/hidden")
        #expect(identity.limitations.contains { $0.contains("came from the kernel") })
        code.kernelPath = nil
        let other = AuditTokenFixtures.synthetic(pid: 4243)
        fake.register(code, auditToken: other)
        let none = try resolver.resolve(auditToken: other)
        #expect(none.executablePath == nil, "no pid-based lookup is substituted")
        #expect(none.limitations.contains { $0.contains("Neither Security nor the kernel") })
    }

    @Test("the resolution time comes from the injected clock")
    func resolutionTimeComesFromTheInjectedClock() throws {
        fake.register(.apple(identifier: "com.apple.fake"), auditToken: token)
        #expect(try resolver.resolve(auditToken: token).resolvedAt == clock.now())
        clock.advance(by: 90)
        #expect(try resolver.resolve(auditToken: token).resolvedAt == clock.now())
    }

    @Test("the full token is looked up and a stale pid version does not fall back to the pid")
    func fullTokenIsLookedUpAndAStalePidVersionDoesNotFallBackToThePid() throws {
        fake.register(.apple(identifier: "com.apple.fake"), auditToken: token)
        _ = try resolver.resolve(auditToken: token)
        #expect(fake.lookedUpTokens == [token])
        let stale = AuditTokenFixtures.synthetic(pid: 4242, pidVersion: 2)
        let error = #expect(throws: IdentityResolutionError.self) { try resolver.resolve(auditToken: stale) }
        guard case .guestLookupFailed = error else {
            Issue.record("\(String(describing: error))")
            return
        }
        #expect(fake.lookedUpTokens == [token, stale], "the stale token was looked up as it is")
    }

    @Test(
        "both resolvers use one status table",
        arguments: [errSecSuccess, errSecCSUnsigned, errSecCSSignatureFailed, errSecCSSignatureInvalid, errSecCSBadObjectFormat, errSecCSNoSuchCode, 123_456]
            as [OSStatus])
    func bothResolversUseOneStatusTable(status: OSStatus) throws {
        fake.register(.otherAnchor(identifier: "org.example.table").failing(with: status), auditToken: token)
        let identity = try resolver.resolve(auditToken: token)
        let report = try checker.inspect(auditToken: token)
        #expect(identity.signature.validity == DynamicSignatureValidity(securityStatus: status), "\(status)")
        #expect(report.runningValidity == identity.signature.validity, "\(status): the resolver and the checker agree")
        #expect(report.runningValidationStatus == identity.signature.validationStatus, "\(status)")
    }
}
