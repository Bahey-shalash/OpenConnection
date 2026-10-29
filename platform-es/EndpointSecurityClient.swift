import Foundation
import Synchronization
import EndpointSecurity
import ProcessIdentityBoundary
import PolicyWire

/// The Endpoint Security client. Subscribes to NOTIFY_EXEC and NOTIFY_EXIT only (observation, never authorization: it cannot block
/// or delay a process). Needs com.apple.developer.endpoint-security.client, root and the user's approval; without them `start` throws a
/// typed error and nothing else happens. Source only in this repository: it has never been run, because no such entitlement exists here.
final class ESProcessLifecycleSource: ProcessLifecycleSource {
    static let subscribedEvents = [ES_EVENT_TYPE_NOTIFY_EXEC, ES_EVENT_TYPE_NOTIFY_EXIT]
    private let client = Mutex<ESClientReference?>(nil)

    func start(handler: @escaping @Sendable (ProcessLifecycleEvent) -> Void) throws {
        try client.withLock { client in
            guard client == nil else { throw ProcessLifecycleSourceError.alreadyStarted }
            client = try Self.subscribe(handler)
        }
    }

    /// A new client subscribed to exec and exit, with this extension's own process muted.
    private static func subscribe(_ handler: @escaping @Sendable (ProcessLifecycleEvent) -> Void) throws -> ESClientReference {
        var created: OpaquePointer?
        let result = es_new_client(&created) { _, message in
            if let event = ESEventConversion.event(from: message) { handler(event) }
        }
        guard result == ES_NEW_CLIENT_RESULT_SUCCESS, let created else { throw Self.error(for: result) }
        // The extension's own work generates no events worth reporting.
        if let token = try? AuditProcessIdentity.currentProcessAuditToken(), token.count == MemoryLayout<audit_token_t>.size {
            var own = token.withUnsafeBytes { $0.loadUnaligned(as: audit_token_t.self) }
            _ = es_mute_process(created, &own)
        }
        var events = Self.subscribedEvents
        guard es_subscribe(created, &events, UInt32(events.count)) == ES_RETURN_SUCCESS else {
            es_delete_client(created)
            throw ProcessLifecycleSourceError.subscribeFailed
        }
        return ESClientReference(client: created)
    }

    func stop() {
        let current = client.withLock { client -> ESClientReference? in
            defer { client = nil }
            return client
        }
        guard let current else { return }
        _ = es_unsubscribe_all(current.client)
        _ = es_delete_client(current.client)
    }

    static func error(for result: es_new_client_result_t) -> ProcessLifecycleSourceError {
        switch result {
        case ES_NEW_CLIENT_RESULT_ERR_NOT_ENTITLED: .notEntitled
        case ES_NEW_CLIENT_RESULT_ERR_NOT_PERMITTED: .notPermitted
        case ES_NEW_CLIENT_RESULT_ERR_NOT_PRIVILEGED: .notPrivileged
        case ES_NEW_CLIENT_RESULT_ERR_TOO_MANY_CLIENTS: .tooManyClients
        case ES_NEW_CLIENT_RESULT_ERR_INVALID_ARGUMENT: .invalidArgument
        default: .internalError
        }
    }
}
