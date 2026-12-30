import SharedTestSupport
import Testing

@testable import DaemonHost

/// The dynamic store of this machine, read only.
@Suite(.tags(.integration))
struct SystemNetworkServicesIntegrationTests {
    @Test("the machine's services are reported before start returns, and it can be stopped and started again")
    func theMachinesServicesAreReported() {
        let system = SystemNetworkServices()
        let reports = LockedBox(0)
        system.start { _ in reports.value += 1 }
        #expect(reports.value >= 1)
        system.cancel()
        system.start { _ in reports.value += 1 }
        system.cancel()
        #expect(reports.value >= 2)
    }
}
