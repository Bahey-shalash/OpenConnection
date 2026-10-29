import Foundation
import Synchronization

struct DNSProxyStatisticsSnapshot: Equatable, Sendable {
    var received = 0, answered = 0, dropped = 0
    var formatErrors = 0, notImplemented = 0, refused = 0, serverFailures = 0
    var truncatedForClient = 0, overloaded = 0, malformedStreams = 0
    var observationsRecorded = 0, observationsFailed = 0, observationsSkipped = 0
    /// Queries answered locally because a deny rule blocks the name (counted apart from `answered`).
    var blocked = 0
}
/// The proxy's running counters, shared by every flow.
final class DNSProxyStatistics: Sendable {
    private let value = Mutex(DNSProxyStatisticsSnapshot())
    func update(_ change: (inout DNSProxyStatisticsSnapshot) -> Void) { value.withLock { change(&$0) } }
    var snapshot: DNSProxyStatisticsSnapshot { value.withLock { $0 } }
}
