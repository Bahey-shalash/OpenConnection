import Foundation
import XCTest
import Darwin
@testable import ProcessIdentityBoundary

final class AuditProcessIdentityTests: XCTestCase {
    func testKernelSelfTokenFieldsAndDynamicIdentity() throws {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        XCTAssertEqual(token.count, AuditProcessIdentity.auditTokenByteCount)
        let parsed = try AuditProcessIdentity.inspectToken(token)
        XCTAssertEqual(parsed.pid, getpid())
        XCTAssertEqual(parsed.effectiveUserID, geteuid())
        XCTAssertEqual(parsed.realUserID, getuid())
        let resolved = try AuditProcessIdentity.resolveTrustedAuditToken(token)
        XCTAssertEqual(resolved.subject, parsed)
        XCTAssertNotNil(resolved.executablePath)
        XCTAssertEqual(resolved.signature.developerTrust, .notEvaluated)
        // Unsigned/adhoc test executables vary by toolchain. Never upgrade a failed validity check.
        if resolved.signature.validity == .valid {
            XCTAssertEqual(resolved.signature.validationStatus, 0)
        } else {
            XCTAssertFalse(resolved.signature.metadataValidatedAgainstRunningCode)
        }
        print(
            "Self identity: PID/version matched kernel token; metadata status \(resolved.signature.metadataStatus); validation status "
                + "\(resolved.signature.validationStatus); validity \(resolved.signature.validity.rawValue)."
        )
    }

    func testMalformedLengthsAndZeroTokenAreRejected() {
        for size in [0, 1, AuditProcessIdentity.auditTokenByteCount - 1, AuditProcessIdentity.auditTokenByteCount + 1] {
            XCTAssertThrowsError(try AuditProcessIdentity.resolveTrustedAuditToken(Data(count: size))) { error in
                XCTAssertEqual(
                    error as? IdentityResolutionError,
                    .invalidTokenLength(expected: AuditProcessIdentity.auditTokenByteCount, actual: size))
            }
        }
        XCTAssertThrowsError(try AuditProcessIdentity.resolveTrustedAuditToken(Data(count: AuditProcessIdentity.auditTokenByteCount))) { error in
            XCTAssertEqual(error as? IdentityResolutionError, .invalidProcessID(0))
        }
    }

    func testMismatchedProcessVersionDoesNotFallBackToSamePID() throws {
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
        let mismatched = try XCTUnwrap(candidate, "Could not construct a same-PID, different-version negative fixture")
        let changed = try AuditProcessIdentity.inspectToken(mismatched)
        XCTAssertEqual(changed.pid, actual.pid)
        XCTAssertNotEqual(changed.instanceID, actual.instanceID)
        XCTAssertThrowsError(try AuditProcessIdentity.resolveTrustedAuditToken(mismatched)) { error in
            guard case let IdentityResolutionError.guestLookupFailed(status) = error else {
                return XCTFail("Expected audit-token guest lookup rejection, received \(error)")
            }
            XCTAssertNotEqual(status, 0)
            print("Same-PID mismatched-version token rejected by Security with OSStatus \(status).")
        }
    }

    func testKernelPathFallbackNamesExactlyThisProcess() throws {
        // Used when Security cannot read the executable (root daemon, privacy-protected folder).
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let path = try XCTUnwrap(AuditProcessIdentity.kernelExecutablePath(token))
        XCTAssertEqual(
            URL(fileURLWithPath: path).resolvingSymlinksInPath().path,
            URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().path)
        XCTAssertNil(AuditProcessIdentity.kernelExecutablePath(Data([1, 2, 3])), "a malformed token gives no path")
        var stale = token
        stale.withUnsafeMutableBytes { raw in raw.storeBytes(of: UInt32.max, toByteOffset: 28, as: UInt32.self) }  // pid version
        XCTAssertNil(AuditProcessIdentity.kernelExecutablePath(stale), "a token for an older process with the same PID gives no path")
    }
}
