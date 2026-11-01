import Clocks
import PortsTestSupport
import SharedTestSupport
import Testing

/// The live clock moves by itself, so the contract's sleeps of 0.05 s are real wall time. That is the point of the suite.
@Suite(.tags(.integration))
struct SystemClockIntegrationTests {
    @Test("the system clock meets the clock contract")
    func meetsTheClockContract() async throws {
        try await ClockContract.verify(SystemClock(chunk: 0.01)) { _ in }
    }
}
