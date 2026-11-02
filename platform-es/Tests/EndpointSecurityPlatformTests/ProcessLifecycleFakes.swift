import Foundation
import PolicyWire
import Synchronization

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

/// A source whose events are emitted by hand, and whose start can be made to fail.
final class FakeProcessLifecycleSource: ProcessLifecycleSource {
    private struct State {
        var handler: (@Sendable (ProcessLifecycleEvent) -> Void)?
        var startCount = 0, stopCount = 0
    }
    private let state = Mutex(State())
    private let startError: ProcessLifecycleSourceError?
    init(startError: ProcessLifecycleSourceError? = nil) { self.startError = startError }
    var startCount: Int { state.withLock { $0.startCount } }
    var stopCount: Int { state.withLock { $0.stopCount } }
    var isStarted: Bool { state.withLock { $0.handler != nil } }
    func start(handler: @escaping @Sendable (ProcessLifecycleEvent) -> Void) throws {
        try state.withLock { state in
            if let startError { throw startError }
            guard state.handler == nil else { throw ProcessLifecycleSourceError.alreadyStarted }
            state.startCount += 1
            state.handler = handler
        }
    }
    func stop() {
        state.withLock { state in
            state.handler = nil
            state.stopCount += 1
        }
    }
    /// Delivers an event as the OS would, if started. Returns whether anyone received it.
    @discardableResult
    func emit(_ event: ProcessLifecycleEvent) -> Bool {
        let current = state.withLock { $0.handler }
        current?(event)
        return current != nil
    }
}
