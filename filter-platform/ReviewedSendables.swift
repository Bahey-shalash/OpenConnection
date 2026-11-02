import Foundation
import NetworkExtension

// The only `@unchecked Sendable` conformances of this module (CC-PLAT-01, FR-24). Everything else is checked by the compiler: state
// shared between threads sits behind a `Mutex`, in an actor, or on one serial queue that a type below names. Foundation and
// NetworkExtension mark their classes as not Sendable, so the XPC objects and the NetworkExtension flows are held through the holders
// here, and the three classes that are confined to their own queue or lock say why that is safe. A new entry needs the same: a reason
// a reviewer can check. (DNSProxyCore has none; the Endpoint Security module keeps its own list.)

/// A NetworkExtension flow, or one of the endpoint objects its datagram calls take, used by one `NEUDPFlowIO` or `NETCPFlowIO`.
/// Safe: the reference never changes after `init`, and the only calls made through it are the flow's `open`, read, write and close
/// methods, which NetworkExtension serializes on the flow and allows from any thread; an endpoint object is only handed back to them.
struct NEObjectReference<Object: AnyObject>: @unchecked Sendable {
    let object: Object
    init(_ object: Object) { self.object = object }
}

/// The DNS proxy channel's connection. Safe: the reference never changes; the connection is configured and resumed under the
/// channel's lock before anything else sees it, and afterwards the only calls made through it are `remoteObjectProxyWithErrorHandler`
/// and `invalidate`, which `NSXPCConnection` allows from any thread.
struct XPCConnectionReference: @unchecked Sendable {
    let connection: NSXPCConnection
}

/// The same connection held weakly, for its own handlers and its proxies' error handlers, so they never keep it alive. Safe: the weak
/// reference is written once, in `init`, and only read afterwards (the runtime zeroes it atomically when the connection goes).
final class WeakXPCConnection: @unchecked Sendable {
    private(set) weak var connection: NSXPCConnection?
    init(_ connection: NSXPCConnection) { self.connection = connection }
}

/// The anonymous listener endpoint a test channel connects to. Safe: the endpoint is immutable, and it is only read to create a
/// connection.
struct XPCEndpointReference: @unchecked Sendable {
    let endpoint: NSXPCListenerEndpoint
}

/// Safe: every mutable field (the connection, the bridge, the held flows) is read and written only on the provider's serial queue
/// `state`; `clock` is set before `startFilter` and not changed afterwards, and `failMode` is checked `Sendable`. NetworkExtension
/// calls the provider from its own threads, and every entry point moves onto `state` before it touches a field.
extension FilterDataProvider: @unchecked Sendable {}

/// Safe: the bridge's serial `queue` owns every mutable field and runs every callback; the public methods only enqueue on it
/// (`decide` waits for it with `sync`, which its documentation forbids from the queue itself). Its configuration is `let`.
extension XPCDecisionBridge: @unchecked Sendable {}

/// Safe: every mutable field (the running proxy and the start task) is guarded by the provider's `lock`, held only for reads and
/// writes and never across a suspension point; the seams `clock`, `makeSettingsSource` and `settingsRetryInterval` are set before
/// `startProxy`. NetworkExtension calls the provider from its own threads.
@available(macOS 15.4, *)
extension XPCDNSProxyProvider: @unchecked Sendable {}

/// The filter extension's entry point. Safe: it adds no stored property to `FilterDataProvider` (above).
@available(macOS 15.4, *)
extension XPCFilterDataProvider: @unchecked Sendable {}

/// A completion handler NetworkExtension gave a provider's `startProxy` or `stopProxy`, carried into the task that finishes the call.
/// Safe: NetworkExtension accepts the call from any thread, and the provider calls each handler exactly once.
struct NECompletion<Argument>: @unchecked Sendable {
    let handler: (Argument) -> Void
    func callAsFunction(_ argument: Argument) { handler(argument) }
}
