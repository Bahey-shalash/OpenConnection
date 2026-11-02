import Testing

@testable import DaemonHost

/// Pins the Keychain item of the statistics anti-rollback counter (invariants.md D40). The live item is checked in the VM, not here.
struct KeychainGenerationBackendTests {
    /// Pins invariants.md D40: the Keychain generic-password service is `local.openconnection.daemon.traffic-generation`.
    @Test("the Keychain service name is fixed")
    func keychainServiceNameIsFixed() {
        #expect(KeychainGenerationBackend.service == "local.openconnection.daemon.traffic-generation")
    }
}
