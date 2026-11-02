import Foundation

// The only `@unchecked Sendable` conformances of this module (CC-SVC-04, FR-24). Everything else is checked by the compiler:
// state shared between threads sits behind a `Mutex` or in an actor. Foundation marks `NSXPCListener` and `NSXPCConnection` as not
// Sendable, so the listeners and endpoints hold them through these three holders, and each says why that is safe. A new entry
// needs the same: a reason a reviewer can check.

/// The listener a role was created with. Safe: the reference never changes after `init`; the service sets the delegate once,
/// before the listener is activated, and afterwards only calls `activate` and `invalidate`, which `NSXPCListener` serializes
/// internally and allows from any thread.
struct XPCListenerReference: @unchecked Sendable {
    let listener: NSXPCListener
}

/// A live connection in a listener's map. Safe: the reference never changes, the connection is configured and resumed before it
/// is stored, and the only call made through the map afterwards is `invalidate`, which `NSXPCConnection` allows from any thread.
struct XPCConnectionReference: @unchecked Sendable {
    let connection: NSXPCConnection
}

/// The connection a push subscription delivers to, held weakly so the change and DNS hubs never keep a connection alive. Safe:
/// the weak reference is written once, in `init`, and only read afterwards (the runtime zeroes it atomically when the connection
/// goes); the only call made through it is `remoteObjectProxyWithErrorHandler`, which `NSXPCConnection` allows from any thread.
final class WeakXPCConnection: @unchecked Sendable {
    private(set) weak var connection: NSXPCConnection?
    init(_ connection: NSXPCConnection) { self.connection = connection }
}
