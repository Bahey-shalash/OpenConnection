import Foundation
import PortsTestSupport
import Testing

/// Moves `clock` forward by `step` whenever a task is sleeping on it, yielding between checks instead of sleeping, until `condition`
/// holds. It is for a loop that waits on its own timer between rounds (the relay's delivery loop) while the effect under test, such as
/// a reply from an in-process XPC listener, arrives in real time. The real-time `limit` ends only a wait that a regression made
/// endless, and records an issue then.
func advancing(
    _ clock: ManualClock, by step: TimeInterval, until what: String, limit: TimeInterval = 10, sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: () -> Bool
) async {
    let deadline = DispatchTime.now() + limit
    while !condition() {
        guard DispatchTime.now() < deadline else {
            Issue.record("timed out waiting for \(what)", sourceLocation: sourceLocation)
            return
        }
        if clock.sleeperCount > 0 { clock.advance(by: step) }
        await Task.yield()
    }
}
