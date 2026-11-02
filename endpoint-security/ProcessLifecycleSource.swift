import Foundation
import PolicyWire

// Where process lifecycle events come from. The production source is the Endpoint Security client
// (EndpointSecurityClient.swift).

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
