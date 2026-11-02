import Foundation
import Testing

/// Suspends until `condition` holds, yielding between checks instead of sleeping. It is for an effect the code under test is
/// already producing (a link closing, a request arriving at a server). The real-time `limit` ends only a wait that a regression
/// made endless, and records an issue then.
func until(_ what: String, limit: TimeInterval = 10, sourceLocation: SourceLocation = #_sourceLocation, _ condition: () -> Bool) async {
    let deadline = DispatchTime.now() + limit
    while !condition() {
        guard DispatchTime.now() < deadline else {
            Issue.record("timed out waiting for \(what)", sourceLocation: sourceLocation)
            return
        }
        await Task.yield()
    }
}
