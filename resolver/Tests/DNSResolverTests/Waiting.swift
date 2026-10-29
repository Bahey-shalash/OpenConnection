import XCTest

/// Suspends until `condition` holds, yielding between checks instead of sleeping. It is for an effect the code under test is
/// already producing (a link closing, a request arriving at a server). The real-time `limit` ends only a wait that a regression
/// made endless, and fails the test then.
func until(_ what: String, limit: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async {
    let deadline = DispatchTime.now() + limit
    while !condition() {
        guard DispatchTime.now() < deadline else { return XCTFail("timed out waiting for \(what)", file: file, line: line) }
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
