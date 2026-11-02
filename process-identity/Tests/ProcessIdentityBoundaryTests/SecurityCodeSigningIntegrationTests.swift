import Foundation
import PortsTestSupport
import ProcessIdentityTestSupport
import SharedTestSupport
import Testing

@testable import ProcessIdentityBoundary

/// The live Security adapter, on the test process's own audit token, runs the same contracts as the fake (`FakeCodeSigningTests`).
@Suite(.tags(.integration))
struct SecurityCodeSigningIntegrationTests {
    @Test("the live Security adapter meets the code-signing contract")
    func liveAdapterMeetsTheCodeSigningContract() throws {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        #expect(throws: Never.self) { try CodeSigningContract.verify(SecurityCodeSigning(), auditToken: token) }
    }

    @Test("the resolver over the live adapter meets the resolving contract")
    func resolverOverTheLiveAdapterMeetsTheResolvingContract() throws {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let resolver = ProcessIdentityResolver(inspector: SecurityCodeSigning(), clock: ManualClock())
        #expect(throws: Never.self) { try ProcessIdentityResolvingContract.verify(resolver, auditToken: token) }
        #expect(throws: Never.self) { try ProcessIdentityResolvingContract.verify(ProcessIdentityResolver.live, auditToken: token) }
    }
}
