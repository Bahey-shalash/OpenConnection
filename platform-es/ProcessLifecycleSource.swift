import Foundation
import Synchronization
import PolicyWire

// Where process lifecycle events come from. The production source is the Endpoint Security client
// (EndpointSecurityClient.swift); tests and any environment without the entitlement use a fake.

enum ProcessLifecycleSourceError: Error, Equatable {
    /// The extension lacks com.apple.developer.endpoint-security.client (ES_NEW_CLIENT_RESULT_ERR_NOT_ENTITLED).
    case notEntitled
    /// The user has not allowed the extension (Full Disk Access / TCC) (ES_NEW_CLIENT_RESULT_ERR_NOT_PERMITTED).
    case notPermitted
    /// Not running as root (ES_NEW_CLIENT_RESULT_ERR_NOT_PRIVILEGED).
    case notPrivileged
    case tooManyClients, invalidArgument, internalError
    case subscribeFailed
    case alreadyStarted
}

/// A producer of process lifecycle events. `handler` is called on the producer's own queue and must return quickly; the relay only
/// appends to a bounded buffer.
protocol ProcessLifecycleSource: AnyObject, Sendable {
    func start(handler: @escaping @Sendable (ProcessLifecycleEvent) -> Void) throws
    func stop()
}

/// Test double: events are emitted by hand, start can be made to fail.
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
