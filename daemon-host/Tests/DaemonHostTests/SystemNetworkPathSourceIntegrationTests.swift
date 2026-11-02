import SharedTestSupport
import Testing

@testable import DaemonHost

/// The real network path monitor, which needs the machine's network stack.
@Suite(.tags(.integration))
struct SystemNetworkPathSourceIntegrationTests {
    @Test("the real monitor reports a first path and can be started and stopped without any network access of ours")
    func realMonitorReportsAFirstPathAndCanBeStartedAndStopped() async {
        let system = SystemNetworkPathSource()
        let seen = Occurrence()
        system.start { _ in seen.fulfill() }
        await seen.wait(timeout: .seconds(5), "first path report")
        system.cancel()
    }
}
