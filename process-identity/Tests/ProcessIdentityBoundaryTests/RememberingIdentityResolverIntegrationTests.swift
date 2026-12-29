import PortsTestSupport
import ProcessIdentityTestSupport
import SharedTestSupport
import Testing

@testable import ProcessIdentityBoundary

@Suite(.tags(.integration))
struct RememberingIdentityResolverIntegrationTests {
    @Test("over the real kernel it meets the contract and gives the same answer as the full check")
    func overTheRealKernelItGivesTheSameAnswer() throws {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let clock = ManualClock()
        let full = ProcessIdentityResolver(inspector: SecurityCodeSigning.shared, clock: clock)
        let resolver = RememberingIdentityResolver(checking: full, kernel: SecurityCodeSigning.shared, clock: clock)
        let expected = try full.resolve(auditToken: token)
        for _ in 0..<2 {
            #expect(throws: Never.self) { try ProcessIdentityResolvingContract.verify(resolver, auditToken: token) }
            let answer = try resolver.resolve(auditToken: token)
            #expect(answer.executablePath == expected.executablePath && answer.codeDirectoryHash == expected.codeDirectoryHash)
            #expect(answer.signature.validity == expected.signature.validity && answer.signature.developerTrust == expected.signature.developerTrust)
        }
    }
}
