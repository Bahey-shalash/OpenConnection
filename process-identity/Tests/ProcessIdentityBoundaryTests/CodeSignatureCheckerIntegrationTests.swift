import AuditTokenSupport
import Darwin
import Foundation
import PortsTestSupport
import Security
import SharedTestSupport
import Testing

@testable import ProcessIdentityBoundary

/// `CodeSignatureChecker` against real signed system code on this Mac and against executables built by the test itself: one left
/// unsigned and one ad hoc signed (`CodeSignatureFixtures`). The classification and fail-closed cases are in
/// `CodeSignatureCheckerIntegrationTests+Classification.swift`.
@Suite(.tags(.integration))
struct CodeSignatureCheckerIntegrationTests {
    let fixtures = CodeSignatureFixtures()

    // MARK: real system code

    @Test("a system tool on disk is Apple signed, with identifier, CDHash and requirement")
    func systemToolOnDiskIsAppleSignedWithIdentifierCDHashAndRequirement() throws {
        let checker = CodeSignatureChecker()
        let result = try checker.inspect(path: "/usr/bin/true")
        #expect(result.facts.kind == .apple)
        #expect(result.facts.identifier == "com.apple.true")
        #expect(result.facts.teamIdentifier == nil, "operating-system code has no team identifier")
        #expect(result.facts.isPlatformBinary)
        #expect(result.facts.cdHash?.count == 20)
        let cdHash = try #require(result.facts.cdHash)
        #expect(result.cdHashes.contains(cdHash))
        #expect(result.validity == .valid)
        #expect(result.validationStatus == 0)
        let requirement = try #require(result.facts.designatedRequirement)
        #expect(requirement.contains("com.apple.true"), "\(requirement)")
        #expect(CodeSignatureChecker.isWellFormedRequirement(requirement))
    }

    @Test("an application bundle is checked as a bundle")
    func applicationBundleIsCheckedAsABundle() throws {
        let checker = CodeSignatureChecker()
        let result = try checker.inspect(path: "/System/Applications/Calculator.app")
        #expect(result.path == "/System/Applications/Calculator.app")
        #expect(result.facts.identifier == "com.apple.calculator")
        #expect(result.facts.kind == .apple)
        #expect(result.validity == .valid)
        #expect(!result.resourcesValidated)
        let requirement = try #require(result.facts.designatedRequirement)
        #expect(requirement.contains("com.apple.calculator"))
    }

    @Test("full depth also hashes the resources")
    func fullDepthAlsoHashesResources() throws {
        let checker = CodeSignatureChecker(depth: .full)
        let result = try checker.inspect(path: "/System/Applications/Calculator.app")
        #expect(result.resourcesValidated)
        #expect(result.validity == .valid)
    }

    @Test("a stored requirement is satisfied by its own code and not by others")
    func storedRequirementIsSatisfiedByItsOwnCodeAndNotByOthers() throws {
        let checker = CodeSignatureChecker()
        let trueRequirement = try #require(checker.inspect(path: "/usr/bin/true").facts.designatedRequirement)
        #expect(checker.evaluate(requirement: trueRequirement, path: "/usr/bin/true") == .satisfied)
        #expect(checker.evaluate(requirement: "identifier \"com.apple.true\" and anchor apple", path: "/usr/bin/true") == .satisfied)
        // Another Apple program does not satisfy it, and neither does a developer-team requirement.
        #expect(checker.evaluate(requirement: trueRequirement, path: "/usr/bin/false").isUnsatisfied, "false must not satisfy the requirement of true")
        #expect(
            checker.evaluate(requirement: "anchor apple generic and certificate leaf[subject.OU] = \"ABCDE12345\"", path: "/usr/bin/true")
                .isUnsatisfied)
        #expect(
            checker.evaluate(requirement: trueRequirement, path: "/System/Applications/Calculator.app") == .unsatisfied(status: errSecCSReqFailed))
        #expect(checker.evaluate(requirement: "identifier (", path: "/usr/bin/true").isMalformed)
        #expect(!CodeSignatureChecker.isWellFormedRequirement(""))
        #expect(!CodeSignatureChecker.isWellFormedRequirement("not a requirement ("))
        #expect(CodeSignatureChecker.isWellFormedRequirement("anchor apple"))
    }

    @Test("a running system program is Apple's and everything else is not")
    func isAppleProgramIsTrueForRunningSystemCodeAndFalseForEverythingElse() throws {
        let checker = CodeSignatureChecker()
        // A running Apple platform binary (the token comes from the kernel for the child's pid).
        let (sleeper, appleToken) = try fixtures.startSleeper()
        #expect(checker.isAppleProgram(auditToken: appleToken))
        // An ad hoc signed program of our own is not Apple's, however it names itself.
        let adhoc = try fixtures.launch(try fixtures.build("apple-adhoc", in: try fixtures.directory()))
        #expect(!checker.isAppleProgram(auditToken: adhoc.token))
        // A token that names no process, a short token and an empty one are not Apple's.
        var gone = appleToken
        gone.withUnsafeMutableBytes { $0.storeBytes(of: Int32.max, toByteOffset: 20, as: Int32.self) }
        #expect(!checker.isAppleProgram(auditToken: gone))
        #expect(!checker.isAppleProgram(auditToken: appleToken.prefix(8)))
        #expect(!checker.isAppleProgram(auditToken: Data()))
        // Once the process has ended the same token no longer resolves.
        sleeper.terminate()
        sleeper.waitUntilExit()
        #expect(!checker.isAppleProgram(auditToken: appleToken))
    }

    @Test("a missing path is an error, not a fabricated identity")
    func missingPathIsAnErrorNotAFabricatedIdentity() {
        let checker = CodeSignatureChecker()
        #expect(throws: (any Error).self) { try checker.inspect(path: "/nonexistent/OpenConnection-test.app") }
        #expect(checker.evaluate(requirement: "anchor apple", path: "/nonexistent/OpenConnection-test.app").isIndeterminate)
    }

    // MARK: cache by (path, CDHash)

    @Test("static facts are cached by path and CDHash")
    func staticFactsAreCachedByPathAndCDHash() throws {
        let checker = CodeSignatureChecker()
        _ = try checker.inspect(path: "/usr/bin/true")
        let first = checker.cacheStatistics
        #expect(first.entries == 1)
        #expect(first.misses == 1)
        #expect(first.hits == 0)
        _ = try checker.inspect(path: "/usr/bin/true")
        _ = try checker.inspect(path: "/usr/bin/true")
        #expect(checker.cacheStatistics.hits == 2)
        #expect(checker.cacheStatistics.entries == 1)
        _ = try checker.inspect(path: "/usr/bin/false")
        #expect(checker.cacheStatistics.entries == 2, "a different path (and CDHash) is a different entry")
    }

    @Test("requirement outcomes are cached and expire")
    func requirementOutcomesAreCachedAndExpire() {
        let clock = ManualClock()
        let checker = CodeSignatureChecker(timeToLive: 60, clock: clock)
        let requirement = "identifier \"com.apple.true\" and anchor apple"
        #expect(checker.evaluate(requirement: requirement, path: "/usr/bin/true") == .satisfied)
        let afterFirst = checker.cacheStatistics
        #expect(afterFirst.requirementEntries == 1)
        #expect(checker.evaluate(requirement: requirement, path: "/usr/bin/true") == .satisfied)
        #expect(checker.cacheStatistics.hits == afterFirst.hits + 1)
        clock.advance(by: 61)
        #expect(checker.evaluate(requirement: requirement, path: "/usr/bin/true") == .satisfied)
        #expect(checker.cacheStatistics.misses == afterFirst.misses + 1, "an entry older than the time to live is recomputed")
    }

    @Test("the cache is bounded")
    func cacheIsBounded() throws {
        let checker = CodeSignatureChecker(cacheCapacity: 2)
        for path in ["/usr/bin/true", "/usr/bin/false", "/bin/ls", "/bin/cat"] { _ = try checker.inspect(path: path) }
        #expect(checker.cacheStatistics.entries == 2)
        checker.clearCache()
        #expect(checker.cacheStatistics.entries == 0)
    }

    // MARK: our own executables: unsigned and ad hoc

    @Test("an unsigned executable is reported unsigned and satisfies nothing")
    func unsignedExecutableIsReportedUnsignedAndSatisfiesNothing() throws {
        let unsigned = try fixtures.build("unsigned-fixture", in: try fixtures.directory(), unsigned: true)
        let checker = CodeSignatureChecker()
        let result = try checker.inspect(path: unsigned.path)
        #expect(result.facts.kind == .unsigned)
        #expect(result.validity == .unsigned)
        #expect(result.validationStatus == errSecCSUnsigned)
        #expect(result.facts.cdHash == nil)
        #expect(result.facts.teamIdentifier == nil)
        #expect(result.facts.designatedRequirement == nil)
        #expect(checker.evaluate(requirement: "anchor apple", path: unsigned.path) == .unsatisfied(status: errSecCSUnsigned))
        #expect(checker.evaluate(requirement: "identifier \"unsigned-fixture\"", path: unsigned.path) == .unsatisfied(status: errSecCSUnsigned))
    }

    @Test("an ad hoc executable on disk designates its exact build")
    func adHocExecutableOnDisk() throws {
        let adhoc = try fixtures.build("adhoc-fixture", in: try fixtures.directory())
        let result = try CodeSignatureChecker().inspect(path: adhoc.path)
        #expect(result.facts.kind == .adHoc)
        #expect(result.validity == .valid)
        #expect(result.facts.teamIdentifier == nil)
        #expect(!result.facts.isPlatformBinary)
        #expect(result.facts.cdHash?.count == 20)
        // An ad hoc signature has no identity to anchor a requirement to: it designates the exact build.
        let requirement = try #require(result.facts.designatedRequirement)
        let cdHash = try #require(result.facts.cdHash)
        let hex = cdHash.map { String(format: "%02x", $0) }.joined()
        #expect(requirement.contains(hex), "\(requirement)")
    }

    @Test("a running ad hoc process is checked dynamically and its file statically")
    func runningAdHocProcessIsCheckedDynamicallyAndItsBundleStatically() throws {
        let adhoc = try fixtures.build("running-fixture", in: try fixtures.directory())
        let (_, token) = try fixtures.launch(adhoc)
        let checker = CodeSignatureChecker()
        let report = try checker.inspect(auditToken: token)
        #expect(report.executablePath.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path } == adhoc.resolvingSymlinksInPath().path)
        #expect(report.running.kind == .adHoc)
        #expect(report.runningValidity == .valid)
        #expect(report.runningMetadataValidated)
        #expect(report.running.teamIdentifier == nil)
        #expect(report.running.identifier == "running-fixture")
        #expect(report.running.cdHash?.count == 20)
        let disk = try #require(report.onDisk)
        #expect(disk.validity == .valid)
        #expect(disk.facts.cdHash == report.running.cdHash)
        #expect(report.onDiskMatchesRunning == true)
        #expect(report.running.designatedRequirement == disk.facts.designatedRequirement)
        // The stored requirement of this process is satisfied by it, a different one is not.
        let designated = try #require(report.running.designatedRequirement)
        #expect(try checker.evaluate(requirement: designated, auditToken: token) == .satisfied)
        #expect(try checker.evaluate(requirement: "identifier \"running-fixture\"", auditToken: token) == .satisfied)
        #expect(try checker.evaluate(requirement: "identifier \"some.other.program\"", auditToken: token).isUnsatisfied)
        #expect(try checker.evaluate(requirement: "anchor apple", auditToken: token).isUnsatisfied, "ad hoc code is not anchored in Apple")
        #expect(try checker.evaluate(requirement: "(((", auditToken: token).isMalformed)
        // And it agrees with the existing resolver.
        let resolved = try AuditProcessIdentity.resolveTrustedAuditToken(token)
        #expect(resolved.codeDirectoryHash == report.running.cdHash)
        #expect(resolved.codeIdentifier == report.running.identifier)
    }

    /// Updaters replace a program by renaming a new file over the old one. The running image keeps the unlinked inode, and
    /// Security can then no longer name its code: the lookup fails (observed OSStatus 100002, ENOENT). The point of
    /// the test is the safety property: the old process is never reported with the new file's identity.
    @Test("replacing the file under a running process never yields the new file's identity")
    func replacingTheFileUnderARunningProcessNeverYieldsTheNewFilesIdentity() throws {
        let directory = try fixtures.directory()
        let adhoc = try fixtures.build("replaced-fixture", in: directory, variant: "old")
        let (_, token) = try fixtures.launch(adhoc)
        let checker = CodeSignatureChecker()
        let before = try checker.inspect(auditToken: token)
        #expect(before.onDiskMatchesRunning == true)
        let designated = try #require(before.running.designatedRequirement)
        let oldHash = try #require(before.running.cdHash)
        let replacement = try fixtures.build("replaced-fixture-next", in: directory, variant: "new")
        _ = try FileManager.default.replaceItemAt(adhoc, withItemAt: replacement)
        do {
            let after = try checker.inspect(auditToken: token)
            // If a later OS can still name the old image, it must be reported as such, and the file as different.
            #expect(after.running.cdHash == oldHash)
            #expect(after.onDiskMatchesRunning == false)
        } catch IdentityResolutionError.guestLookupFailed(let status) {
            #expect(status != 0)
        }
        // A new launch from that path does not satisfy the requirement stored for the old build.
        let disk = try checker.inspect(path: adhoc.path)
        #expect(disk.facts.cdHash != oldHash)
        #expect(checker.evaluate(requirement: designated, path: adhoc.path).isUnsatisfied, "a replaced ad hoc binary must not satisfy the old pin")
    }

    // MARK: tokens and our own process

    @Test("this process agrees with the resolver")
    func ownProcessAgreesWithTheResolver() throws {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let report = try CodeSignatureChecker().inspect(auditToken: token)
        let resolved = try AuditProcessIdentity.resolveTrustedAuditToken(token)
        #expect(report.running.cdHash == resolved.codeDirectoryHash)
        #expect(report.running.identifier == resolved.codeIdentifier)
        #expect(report.running.teamIdentifier == resolved.teamIdentifier)
        #expect(report.executablePath == resolved.executablePath)
        #expect(report.runningMetadataValidated == resolved.signature.metadataValidatedAgainstRunningCode)
        if report.running.kind == .apple { #expect(report.running.teamIdentifier == nil) }
        if let requirement = report.running.designatedRequirement {
            #expect(try CodeSignatureChecker().evaluate(requirement: requirement, auditToken: token) == .satisfied)
        }
    }

    @Test("a running program of macOS is trusted through its real certificate")
    func aRunningProgramOfTheSystemIsTrusted() throws {
        let identity = try AuditProcessIdentity.resolveTrustedAuditToken(fixtures.startSleeper().token)
        #expect(identity.codeIdentifier == "com.apple.sleep")
        #expect(identity.signature.developerTrust == .trusted)
    }

    @Test("stale or malformed tokens are rejected without a pid fallback")
    func staleOrMalformedTokensAreRejectedWithoutPIDFallback() throws {
        let checker = CodeSignatureChecker()
        #expect(throws: (any Error).self) { try checker.inspect(auditToken: Data(count: 3)) }
        #expect(throws: (any Error).self) { try checker.inspect(auditToken: Data(count: AuditProcessIdentity.auditTokenByteCount)) }
        #expect(throws: (any Error).self) { try checker.evaluate(requirement: "anchor apple", auditToken: Data(count: 3)) }
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let actual = try AuditProcessIdentity.inspectToken(token)
        var mismatched: Data?
        for index in token.indices {
            var modified = token
            modified[index] ^= 0x80
            if let parsed = try? AuditProcessIdentity.inspectToken(modified), parsed.pid == actual.pid, parsed.pidVersion != actual.pidVersion {
                mismatched = modified
                break
            }
        }
        let stale = try #require(mismatched)
        let error = #expect(throws: IdentityResolutionError.self) { try checker.inspect(auditToken: stale) }
        guard case .guestLookupFailed = error else {
            Issue.record("\(String(describing: error))")
            return
        }
        #expect(throws: (any Error).self) { try checker.evaluate(requirement: "anchor apple", auditToken: stale) }
    }
}
