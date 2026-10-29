import Clocks
import PortsTestSupport
import XCTest

/// The observation time of the flows the tests build by hand: the live time, because the real service and history they talk to reject a
/// flow dated in the future.
var testObservedAt: Date { SystemClock().now() }

/// Suspends until `condition` holds, yielding between checks instead of sleeping. It is for an effect the code under test is
/// already producing (a flow resumed, a reply arriving from an in-process XPC listener). The real-time `limit` ends only a wait
/// that a regression made endless, and fails the test then.
func until(_ what: String, limit: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async {
    let deadline = DispatchTime.now() + limit
    while !condition() {
        guard DispatchTime.now() < deadline else { return XCTFail("timed out waiting for \(what)", file: file, line: line) }
        await Task.yield()
    }
}

/// `until` for a condition that has to be awaited, such as the state of an actor.
func until(_ what: String, limit: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line, _ condition: () async -> Bool) async {
    let deadline = DispatchTime.now() + limit
    while !(await condition()) {
        guard DispatchTime.now() < deadline else { return XCTFail("timed out waiting for \(what)", file: file, line: line) }
        await Task.yield()
    }
}

/// Like `until`, but moves `clock` forward by `step` whenever a task is sleeping on it, for a loop that waits on its own timer between
/// rounds (a poll, a retry). It returns once `condition` holds.
func advancing(
    _ clock: ManualClock, by step: TimeInterval, until what: String, limit: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line,
    _ condition: () -> Bool
) async {
    let deadline = DispatchTime.now() + limit
    while !condition() {
        guard DispatchTime.now() < deadline else { return XCTFail("timed out waiting for \(what)", file: file, line: line) }
        if clock.sleeperCount > 0 { clock.advance(by: step) }
        await Task.yield()
    }
}

/// A flag a task sets when it ends, for `until` to watch.
final class Ended: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}
