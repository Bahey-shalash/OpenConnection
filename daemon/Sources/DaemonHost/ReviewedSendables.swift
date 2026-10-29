import Foundation

// The only `@unchecked Sendable` conformance of this module (CC-ARCH-04, FR-24). Everything else is checked by the compiler: state shared
// between threads sits behind a `Mutex` or in an actor. Foundation marks `NSXPCListener` as not Sendable, so the one value that carries
// listeners across actors, `ListenerOverride`, holds them through this holder, and it says why that is safe. A new entry needs the same:
// a reason a reviewer can check. (The service module keeps its own list in `PolicyService/ReviewedSendables.swift`.)

/// A listener a caller creates and hands to `DaemonRuntime.start(listeners:)`. Safe: the reference never changes after `init`; the caller
/// creates the listener and does not touch it again, `start` is the one reader and passes it straight to a listener role of the service,
/// which sets the delegate before it activates the listener and afterwards only calls `activate` and `invalidate`, both of which
/// `NSXPCListener` serializes internally and allows from any thread. Tests also read its `endpoint`, which is immutable.
struct XPCListenerReference: @unchecked Sendable {
    let listener: NSXPCListener
}
