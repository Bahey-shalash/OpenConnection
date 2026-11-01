import Foundation
import PortsTestSupport
import Testing

@testable import DNSSettingsConversion

/// The wait uninstall uses (`PendingRequests` in `Sources/DeploymentSupport.swift`, BUG-DEP-04). Time comes from `ManualClock`.
@MainActor
struct PendingRequestsTests {
    /// Pins BUG-DEP-04: nothing pending means no wait.
    @Test("with nothing pending the wait returns at once and starts no timer")
    func nothingPendingReturnsAtOnce() async {
        let clock = ManualClock()
        let pending = PendingRequests<Int>(clock: clock)
        let answered = await pending.waitUntilEmpty(limit: 30)
        #expect(answered)
        #expect(clock.sleeperCount == 0, "no timer is started when there is nothing to wait for")
    }

    /// Pins BUG-DEP-04: the wait ends when the last request ends (completed or failed alike), not before and not after a fixed time.
    @Test("the wait ends when the last request has ended")
    func waitsUntilEveryRequestHasEnded() async {
        let clock = ManualClock()
        let pending = PendingRequests<Int>(clock: clock)
        pending.begin(1)
        pending.begin(2)
        var result: Bool?
        let waiter = Task { @MainActor in result = await pending.waitUntilEmpty(limit: 60) }
        await clock.waitForSleepers()
        #expect(result == nil)
        pending.end(1)
        #expect(result == nil, "one request is still pending")
        pending.end(2)
        await waiter.value
        #expect(result == true)
        #expect(pending.isEmpty)
    }

    /// Pins BUG-DEP-04: if the user never answers, the wait gives up with `false` (the daemon stays registered) and the request stays recorded.
    @Test("a wait that reaches its limit gives up and keeps the request")
    func waitGivesUpAfterTheLimitAndKeepsTheRequest() async {
        let clock = ManualClock()
        let pending = PendingRequests<Int>(clock: clock)
        pending.begin(7)
        let waiter = Task { @MainActor in await pending.waitUntilEmpty(limit: 300) }
        await clock.waitForSleepers()
        clock.advance(by: 299)
        #expect(clock.sleeperCount == 1, "the limit has not passed yet")
        clock.advance(by: 1)
        let answered = await waiter.value
        #expect(!answered)
        #expect(!pending.isEmpty)
        pending.end(7)
        #expect(pending.isEmpty)
    }

    /// Ending a request nobody began changes nothing, and two waiters are both released.
    @Test("ending an unknown request changes nothing and every waiter is released")
    func unknownKeyIsIgnoredAndEveryWaiterIsReleased() async {
        let clock = ManualClock()
        let pending = PendingRequests<Int>(clock: clock)
        pending.end(99)
        pending.begin(1)
        pending.end(99)
        #expect(!pending.isEmpty)
        var results: [Bool] = []
        let first = Task { @MainActor in results.append(await pending.waitUntilEmpty(limit: 60)) }
        let second = Task { @MainActor in results.append(await pending.waitUntilEmpty(limit: 60)) }
        await clock.waitForSleepers(2)
        pending.end(1)
        await first.value
        await second.value
        #expect(results == [true, true])
    }
}
