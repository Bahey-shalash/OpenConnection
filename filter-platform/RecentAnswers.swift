import DNSProxyCore
import Foundation
import PolicyWire
import Synchronization

/// The last lookups the DNS proxy answered, for a policy service that starts anew.
///
/// The service knows only from these which name an address belongs to, and keeps that in memory. After a crash a connection that waited for an
/// answer came back with the bare address: the person was asked again without the name, and "Allow" for the site did not let the connection
/// through. The proxy and the filter run in one process that outlives the service, so the filter hands these over before it asks about any
/// connection. Nothing is written to the disk.
final class RecentAnswers: Sendable {
    /// The one the proxy fills and the filter reads, in the extension.
    static let shared = RecentAnswers()
    static let maximumCount = 128
    static let maximumBytes = 131_072

    private struct Entry {
        let envelope: DNSObservationEnvelope
        /// In the clock's `elapsed()`: a correction of the clock must make no answer younger or older.
        let seen: TimeInterval
        var bytes: Int { envelope.appAuditToken.count + envelope.query.count + envelope.response.count }
        /// The same question by the same program, whatever number the program gave it.
        func isRepeated(by other: Entry) -> Bool {
            envelope.appAuditToken == other.envelope.appAuditToken && envelope.query.dropFirst(2) == other.envelope.query.dropFirst(2)
        }
    }
    /// Oldest first.
    private let entries = Mutex<[Entry]>([])
    private let teller = Mutex<(@Sendable (Data) -> Void)?>(nil)

    func keep(_ envelope: DNSObservationEnvelope, at now: TimeInterval) {
        let new = Entry(envelope: envelope, seen: now)
        guard new.bytes <= Self.maximumBytes else { return }
        entries.withLock { entries in
            entries.removeAll { $0.isRepeated(by: new) }
            entries.append(new)
            var bytes = entries.reduce(0) { $0 + $1.bytes }
            var gone = 0
            while entries.count - gone > Self.maximumCount || bytes > Self.maximumBytes {
                bytes -= entries[gone].bytes
                gone += 1
            }
            entries.removeFirst(gone)
        }
    }
    /// Hands an answer the proxy could not tell the service to the filter, which is connected again sooner after the service was away.
    func passOn(_ payload: Data) { teller.withLock { $0 }?(payload) }
    /// Who tells the service then.
    func setTeller(_ tell: @escaping @Sendable (Data) -> Void) { teller.withLock { $0 = tell } }

    /// What was kept, oldest first, each with its age: an answer must not count for longer because it is told twice.
    func all(at now: TimeInterval) -> [DNSObservationEnvelope] {
        entries.withLock { $0 }.map { entry in
            var envelope = entry.envelope
            envelope.secondsAgo = max(0, now - entry.seen)
            return envelope
        }
    }
}
