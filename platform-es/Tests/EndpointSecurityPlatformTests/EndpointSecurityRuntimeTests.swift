import Clocks
import Foundation
import PolicyWire
import PortsTestSupport
import Testing

@testable import EndpointSecurityPlatform

struct EndpointSecurityRuntimeTests {
    // MARK: runtime

    @Test("runtime starts relay then source and stops both")
    func runtimeStartsRelayThenSourceAndStopsBoth() async throws {
        let source = FakeProcessLifecycleSource()
        let sender = RecordingSender()
        let clock = ManualClock()
        let runtime = EndpointSecurityRuntime(source: source, relay: ProcessLifecycleRelay(sender: sender, interval: 0.01, clock: clock))
        try runtime.start()
        #expect(source.isStarted)
        #expect(throws: (any Error).self) { try runtime.start() }
        #expect(source.emit(exitEvent(5)))
        await advancing(clock, by: 0.01, until: "the relay delivers the event") { !sender.all.isEmpty }
        #expect(sender.all.count == 1, "the background loop delivers without an explicit flush")
        runtime.stop()
        #expect(!source.isStarted)
        #expect(try !source.emit(exitEvent(6)))
    }

    @Test("runtime that cannot start the source reports the error and leaves nothing running")
    func runtimeThatCannotStartTheSourceReportsTheErrorAndLeavesNothingRunning() throws {
        let source = FakeProcessLifecycleSource(startError: .notEntitled)
        let runtime = EndpointSecurityRuntime(source: source, relay: ProcessLifecycleRelay(sender: RecordingSender()))
        #expect(throws: ProcessLifecycleSourceError.notEntitled) { try runtime.start() }
        #expect(!source.isStarted)
        runtime.stop()
    }
}
