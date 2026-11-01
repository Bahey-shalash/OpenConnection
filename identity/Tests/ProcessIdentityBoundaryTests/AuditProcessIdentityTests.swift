import Foundation
import Testing

@testable import ProcessIdentityBoundary

/// The parsing half of `AuditProcessIdentity`. The kernel and Security halves are in `AuditProcessIdentityIntegrationTests`.
struct AuditProcessIdentityTests {
    private static let tokenSize = AuditProcessIdentity.auditTokenByteCount

    @Test(
        "a token of the wrong length is rejected with both lengths",
        arguments: [0, 1, AuditProcessIdentityTests.tokenSize - 1, AuditProcessIdentityTests.tokenSize + 1])
    func wrongLengthIsRejected(size: Int) {
        #expect(
            throws: IdentityResolutionError.invalidTokenLength(expected: Self.tokenSize, actual: size)
        ) { try AuditProcessIdentity.resolveTrustedAuditToken(Data(count: size)) }
    }

    @Test("a token of zeros names no process")
    func zeroTokenNamesNoProcess() {
        #expect(throws: IdentityResolutionError.invalidProcessID(0)) {
            try AuditProcessIdentity.resolveTrustedAuditToken(Data(count: Self.tokenSize))
        }
    }
}
