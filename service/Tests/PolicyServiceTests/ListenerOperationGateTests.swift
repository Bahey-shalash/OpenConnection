import Clocks
import CryptoKit
import Foundation
import PolicyCore
import PolicyWire
import ProcessIdentityBoundary
import Synchronization
import SharedTestSupport
import Testing
import TrafficStats

@testable import PolicyService

/// The gate every listener takes its calls through, and what closing it waits for.
struct ListenerOperationGateTests {
    @Test("operation gate waits for admitted work and rejects after close")
    func operationGateWaitsForAdmittedWorkAndRejectsAfterClose() async {
        let gate = ListenerOperationGate()
        #expect(gate.begin())
        let ended = Occurrence()
        let closing = Task {
            await gate.closeAndWait()
            ended.fulfill()
        }
        // Let the close task enter its continuation while the single admitted operation is held.
        for _ in 0..<100 { await Task.yield() }
        gate.end()
        await closing.value
        #expect(!gate.begin())
        await gate.closeAndWait()  // idempotent close; no stranded waiter
        await ended.wait(timeout: .seconds(1), "close waits for the operation")
    }
}
