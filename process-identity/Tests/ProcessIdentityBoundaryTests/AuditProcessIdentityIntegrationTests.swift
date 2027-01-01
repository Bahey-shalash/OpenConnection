import Darwin
import Foundation
import SharedTestSupport
import Testing

@testable import ProcessIdentityBoundary

/// `AuditProcessIdentity` against the kernel and the live Security adapter, on this test process's own audit token.
@Suite(.tags(.integration))
struct AuditProcessIdentityIntegrationTests {
    @Test("the kernel's token of this process gives its own fields and a dynamic identity")
    func kernelSelfTokenFieldsAndDynamicIdentity() throws {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        #expect(token.count == AuditProcessIdentity.auditTokenByteCount)
        let parsed = try AuditProcessIdentity.inspectToken(token)
        #expect(parsed.pid == getpid())
        #expect(parsed.effectiveUserID == geteuid())
        #expect(parsed.realUserID == getuid())
        let resolved = try AuditProcessIdentity.resolveTrustedAuditToken(token)
        #expect(resolved.subject == parsed)
        #expect(resolved.executablePath != nil)
        // Unsigned/adhoc test executables vary by toolchain. Never upgrade a failed validity check.
        if resolved.signature.validity == .valid {
            #expect(resolved.signature.validationStatus == 0)
        } else {
            #expect(!resolved.signature.metadataValidatedAgainstRunningCode)
            #expect(resolved.signature.developerTrust != .trusted)
        }
    }

    @Test("a token with another process version is refused and never falls back to the same pid")
    func mismatchedProcessVersionDoesNotFallBackToSamePID() throws {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let actual = try AuditProcessIdentity.inspectToken(token)
        var candidate: Data?
        // Discover which bytes affect pidversion via libbsm; production never assumes token layout.
        for index in token.indices {
            var modified = token
            modified[index] ^= 0x80
            guard let parsed = try? AuditProcessIdentity.inspectToken(modified) else { continue }
            if parsed.pid == actual.pid && parsed.pidVersion != actual.pidVersion && parsed.effectiveUserID == actual.effectiveUserID
                && parsed.realUserID == actual.realUserID && parsed.auditUserID == actual.auditUserID && parsed.auditSessionID == actual.auditSessionID
            {
                candidate = modified
                break
            }
        }
        let mismatched = try #require(candidate, "Could not construct a same-PID, different-version negative fixture")
        let changed = try AuditProcessIdentity.inspectToken(mismatched)
        #expect(changed.pid == actual.pid)
        #expect(changed.instanceID != actual.instanceID)
        let error = #expect(throws: IdentityResolutionError.self) { try AuditProcessIdentity.resolveTrustedAuditToken(mismatched) }
        guard case .guestLookupFailed(let status) = try #require(error, "Expected audit-token guest lookup rejection") else {
            Issue.record("Expected audit-token guest lookup rejection, received \(String(describing: error))")
            return
        }
        #expect(status != 0)
    }

    @Test("the kernel's path fallback names exactly this process")
    func kernelPathFallbackNamesExactlyThisProcess() throws {
        // Used when Security cannot read the executable (root daemon, privacy-protected folder).
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let path = try #require(SecurityCodeSigning.shared.kernelExecutablePath(auditToken: token))
        #expect(
            URL(fileURLWithPath: path).resolvingSymlinksInPath().path
                == URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().path)
        #expect(SecurityCodeSigning.shared.kernelExecutablePath(auditToken: Data([1, 2, 3])) == nil, "a malformed token gives no path")
        var stale = token
        stale.withUnsafeMutableBytes { raw in raw.storeBytes(of: UInt32.max, toByteOffset: 28, as: UInt32.self) }  // pid version
        #expect(SecurityCodeSigning.shared.kernelExecutablePath(auditToken: stale) == nil, "a token for an older process with the same PID gives no path")
    }

    @Test("the static entry points forward to the live default")
    func staticEntryPointsForwardToTheLiveDefault() throws {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let viaStatic = try AuditProcessIdentity.resolveTrustedAuditToken(token)
        let viaLive = try ProcessIdentityResolver.live.resolve(auditToken: token)
        #expect(viaStatic.subject == viaLive.subject)
        #expect(viaStatic.codeDirectoryHash == viaLive.codeDirectoryHash)
        #expect(CodeSignatureChecker.isWellFormedRequirement("anchor apple"))
        #expect(!CodeSignatureChecker.isWellFormedRequirement("((("))
    }
}
