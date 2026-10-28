import Foundation
import PolicyService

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
final class FakeProcessLifecycleSource: ProcessLifecycleSource, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable (ProcessLifecycleEvent) -> Void)?
    private let startError: ProcessLifecycleSourceError?
    private(set) var startCount = 0, stopCount = 0
    init(startError: ProcessLifecycleSourceError? = nil) { self.startError = startError }
    var isStarted: Bool {
        lock.lock()
        defer { lock.unlock() }
        return handler != nil
    }
    func start(handler: @escaping @Sendable (ProcessLifecycleEvent) -> Void) throws {
        lock.lock()
        defer { lock.unlock() }
        if let startError { throw startError }
        guard self.handler == nil else { throw ProcessLifecycleSourceError.alreadyStarted }
        startCount += 1
        self.handler = handler
    }
    func stop() {
        lock.lock()
        handler = nil
        stopCount += 1
        lock.unlock()
    }
    /// Delivers an event as the OS would, if started. Returns whether anyone received it.
    @discardableResult
    func emit(_ event: ProcessLifecycleEvent) -> Bool {
        lock.lock()
        let current = handler
        lock.unlock()
        current?(event)
        return current != nil
    }
}
