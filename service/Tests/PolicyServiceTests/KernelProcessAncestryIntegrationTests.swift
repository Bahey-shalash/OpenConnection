import Clocks
import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import ProcessIdentityBoundary
import SharedTestSupport
import Testing

@testable import PolicyService

/// The ancestor walk on the real process table.
@Suite(.tags(.integration))
struct KernelProcessAncestryIntegrationTests {
    @Test("the ancestry of this process is read from the kernel")
    func kernelAncestryOfThisProcessIsReal() throws {
        let instance = InstanceToken.instanceID(try AuditProcessIdentity.currentProcessAuditToken())
        let chain = try #require(KernelProcessAncestry(liveness: AuditTokenLiveness(codeSigning: SecurityCodeSigning.shared)).ancestors(ofInstanceID: instance))
        #expect(chain.first?.pid == getppid())
        #expect(chain.count <= KernelProcessAncestry.maximumLevels)
        #expect(chain.allSatisfy { $0.pid > 0 })
        if chain.count < KernelProcessAncestry.maximumLevels { #expect(chain.last?.pid == 1) }
        #expect(chain.first?.path != nil, "the parent of a test runner is readable by the same user")
    }
}
