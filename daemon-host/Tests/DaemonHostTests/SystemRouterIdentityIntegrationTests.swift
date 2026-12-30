import SharedTestSupport
import Testing

@testable import DaemonHost

/// The real neighbour table and dynamic store of this machine, read only.
@Suite(.tags(.integration))
struct SystemRouterIdentityIntegrationTests {
    @Test("the machine's own tables are read without a fault, and an address that is no router is unknown")
    func theMachinesOwnTablesAreRead() {
        let system = SystemRouterIdentity()
        #expect(system.hardwareAddress(ofRouter: "192.0.2.1", onInterface: nil) == nil)
        #expect(system.hardwareAddress(ofRouter: "2001:db8::1", onInterface: "en0") == nil)
        #expect(system.hardwareAddress(ofRouter: "not an address", onInterface: nil) == nil)
    }
}
