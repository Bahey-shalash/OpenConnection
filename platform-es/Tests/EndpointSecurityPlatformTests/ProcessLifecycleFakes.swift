import Foundation
import PolicyWire

@testable import EndpointSecurityPlatform

/// Audit tokens that belong to no process: 32 bytes, distinct for each `n`. The relay and the conversion only carry the bytes.
enum FakeAuditToken {
    static func make(_ n: Int32) -> Data { Data(repeating: UInt8(truncatingIfNeeded: n), count: 32) }
}

/// An exit event of the fake process `n`.
func exitEvent(_ n: Int32, sequence: UInt64? = nil) -> ProcessLifecycleEvent {
    ProcessLifecycleEvent(kind: .exit, auditToken: FakeAuditToken.make(n), exitStatus: 0, sequence: sequence)
}

final class RecordingSender: ProcessLifecycleSender, @unchecked Sendable {
    private let lock = NSLock()
    private var accept = true
    private(set) var batches: [ProcessLifecycleBatch] = []
    func setAccepting(_ value: Bool) {
        lock.lock()
        accept = value
        lock.unlock()
    }
    func send(_ batch: ProcessLifecycleBatch) async -> Bool {
        lock.withLock {
            if accept { batches.append(batch) }
            return accept
        }
    }
    var all: [ProcessLifecycleEvent] {
        lock.lock()
        defer { lock.unlock() }
        return batches.flatMap(\.events)
    }
}
