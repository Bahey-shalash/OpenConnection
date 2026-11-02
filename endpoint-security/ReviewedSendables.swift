import Foundation
import EndpointSecurity

// The only `@unchecked Sendable` conformances of this module (CC-PLAT-01, FR-24). Everything else is checked by the compiler: state
// shared between threads sits behind a `Mutex`. Foundation marks its XPC classes as not Sendable and Endpoint Security hands out its
// client as a raw pointer, so the sender and the client hold them through these holders, and each says why that is safe. A new entry
// needs the same: a reason a reviewer can check. (The filter module keeps its own list in `filter-platform/ReviewedSendables.swift`.)

/// The sender's connection. Safe: the reference never changes; the connection is configured and resumed under the sender's lock
/// before anything else sees it, and afterwards the only calls made through it are `remoteObjectProxyWithErrorHandler` and
/// `invalidate`, which `NSXPCConnection` allows from any thread.
struct XPCConnectionReference: @unchecked Sendable {
    let connection: NSXPCConnection
}

/// The same connection held weakly, for its own handlers and its proxies' error handlers, so they never keep it alive. Safe: the weak
/// reference is written once, in `init`, and only read afterwards (the runtime zeroes it atomically when the connection goes).
final class WeakXPCConnection: @unchecked Sendable {
    private(set) weak var connection: NSXPCConnection?
    init(_ connection: NSXPCConnection) { self.connection = connection }
}

/// The anonymous listener endpoint a test sender connects to. Safe: the endpoint is immutable, and it is only read to create a
/// connection.
struct XPCEndpointReference: @unchecked Sendable {
    let endpoint: NSXPCListenerEndpoint
}

/// The `es_client_t` of a started source. Safe: the pointer never changes; it is created, stored and taken back only under the
/// source's lock, and the calls made through it (`es_unsubscribe_all`, `es_delete_client`) are made once, after it was taken.
struct ESClientReference: @unchecked Sendable {
    let client: OpaquePointer
}
