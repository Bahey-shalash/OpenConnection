import Clocks
import PortsTestSupport
import XCTest

@testable import DNSResolver

/// SRP-RES-03: the lifecycle shared by the three upstream exchanges, on a manual clock and a serial queue of the test's own.
final class DeadlineExchangeTests: XCTestCase {
    private let queue = DispatchQueue(label: "local.openconnection.dns.test-exchange")
    private let clock = ManualClock()

    private func make() -> DeadlineExchange<Int> { DeadlineExchange(queue: queue, clock: clock) }

    func testTheDeadlineRunsTheExpireClosureAndTheExchangeEndsOnce() async throws {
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
        XCTAssertNil(queue.sync { exchange.outcome }, "still running before the deadline")
        clock.advance(by: 0.1)
        do {
            _ = try await result.value
            XCTFail("the exchange never ended")
        } catch { XCTAssertEqual(error as? ResolverError, .timeout) }
        XCTAssertEqual(started.value, 1)
    }

    func testOnlyTheFirstFinishCountsAndItsCleanupRunsOnce() async throws {
        let exchange = make()
        let cleanups = Counter()
        let later = Counter()
        let value = try await exchange.run(
            timeout: 5,
            start: {
                XCTAssertTrue(exchange.finish(.success(1), cleanup: { cleanups.increment() }))
                XCTAssertFalse(exchange.finish(.success(2), cleanup: { later.increment() }))
                XCTAssertFalse(exchange.finish(.failure(ResolverError.timeout)))
            }, expire: {}, cancel: {})
        XCTAssertEqual(value, 1)
        XCTAssertEqual(cleanups.value, 1)
        XCTAssertEqual(later.value, 0)
        XCTAssertEqual(clock.sleeperCount, 0, "finishing stops the deadline")
    }

    func testAnExchangeFinishedBeforeItStartsEndsAtOnceWithThatOutcomeAndNeverStarts() async throws {
        let exchange = make()
        queue.sync { _ = exchange.finish(.failure(CancellationError())) }
        let started = Counter()
        do {
            _ = try await exchange.run(timeout: 5, start: { started.increment() }, expire: {}, cancel: {})
            XCTFail("a finished exchange ran")
        } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertEqual(started.value, 0)
        XCTAssertEqual(clock.sleeperCount, 0, "no deadline is armed for it")
    }

    func testCancellingTheTaskRunsTheCancelClosureOnTheQueue() async throws {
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
        do {
            _ = try await result.value
            XCTFail("a cancelled exchange answered")
        } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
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
