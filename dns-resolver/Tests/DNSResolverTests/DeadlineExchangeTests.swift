import Clocks
import Foundation
import PortsTestSupport
import SharedTestSupport
import Testing

@testable import DNSResolver

/// SRP-RES-03: the lifecycle shared by the three upstream exchanges, on a manual clock and a serial queue of the test's own.
struct DeadlineExchangeTests {
    private let queue = DispatchQueue(label: "local.openconnection.dns.test-exchange")
    private let clock = ManualClock()

    private func make() -> DeadlineExchange<Int> { DeadlineExchange(queue: queue, clock: clock) }

    @Test("the deadline runs the expire closure and the exchange ends once")
    func deadlineRunsTheExpireClosureAndTheExchangeEndsOnce() async {
        let exchange = make()
        let started = Counter()
        let result = Task {
            try await exchange.run(
                timeout: 5, start: { started.increment() }, expire: { exchange.finish(.failure(ResolverError.timeout)) },
                cancel: { exchange.finish(.failure(CancellationError())) })
        }
        await clock.waitForSleepers(1)
        clock.advance(by: 4.9)
        queue.sync {}
        #expect(queue.sync { exchange.outcome } == nil, "still running before the deadline")
        clock.advance(by: 0.1)
        await #expect(throws: ResolverError.timeout, "the exchange never ended") { try await result.value }
        #expect(started.value == 1)
    }

    @Test("only the first finish counts and its cleanup runs once")
    func onlyTheFirstFinishCountsAndItsCleanupRunsOnce() async throws {
        let exchange = make()
        let cleanups = Counter()
        let later = Counter()
        let finishes = LockedBox<[Bool]>([])
        let value = try await exchange.run(
            timeout: 5,
            start: {
                let first = exchange.finish(.success(1), cleanup: { cleanups.increment() })
                let second = exchange.finish(.success(2), cleanup: { later.increment() })
                let third = exchange.finish(.failure(ResolverError.timeout))
                finishes.value = [first, second, third]
            }, expire: {}, cancel: {})
        // The first finish resumes this test while the start closure is still running.
        queue.sync {}
        let results = finishes.value
        try #require(results.count == 3, "the start closure ran to its end")
        #expect(results[0])
        #expect(!results[1])
        #expect(!results[2])
        #expect(value == 1)
        #expect(cleanups.value == 1)
        #expect(later.value == 0)
        #expect(clock.sleeperCount == 0, "finishing stops the deadline")
    }

    @Test("an exchange finished before it starts ends at once with that outcome and never starts")
    func exchangeFinishedBeforeItStartsEndsAtOnceAndNeverStarts() async {
        let exchange = make()
        queue.sync { _ = exchange.finish(.failure(CancellationError())) }
        let started = Counter()
        await #expect(throws: CancellationError.self, "a finished exchange ran") {
            try await exchange.run(timeout: 5, start: { started.increment() }, expire: {}, cancel: {})
        }
        #expect(started.value == 0)
        #expect(clock.sleeperCount == 0, "no deadline is armed for it")
    }

    @Test("cancelling the task runs the cancel closure on the queue")
    func cancellingTheTaskRunsTheCancelClosureOnTheQueue() async {
        let exchange = make()
        let queue = queue
        let result = Task {
            try await exchange.run(
                timeout: 5, start: {}, expire: {},
                cancel: {
                    dispatchPrecondition(condition: .onQueue(queue))
                    exchange.finish(.failure(CancellationError()))
                })
        }
        await clock.waitForSleepers(1)
        result.cancel()
        await #expect(throws: CancellationError.self, "a cancelled exchange answered") { try await result.value }
        await until("the deadline to be dropped") { clock.sleeperCount == 0 }
    }
}

/// A count that the exchange's queue writes and the test reads.
private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}
