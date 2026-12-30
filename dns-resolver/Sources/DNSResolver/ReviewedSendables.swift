import Foundation

// The only `@unchecked Sendable` conformances of this module (CC-RES-08, FR-24). Everything else is checked by the compiler: shared
// state sits behind a `Mutex`, and the value types are plain `Sendable`. What is left is the exchange and DoH connection classes,
// which hold mutable state that is never locked because exactly one serial `DispatchQueue` touches it. The compiler cannot see a
// queue, so each class says which queue it is and why every access is on it. A new entry needs the same: a reason a reviewer can
// check.

/// The timer of an exchange. Safe: both stored properties are `let`, and the only calls made through them are `DispatchWorkItem.cancel`
/// and `Task.cancel`, which are thread-safe; the item runs once, on the queue it was made for.
extension ClockTimer: @unchecked Sendable {}

/// The lifecycle of one exchange (continuation, deadline, outcome). Safe: it is created for one exchange by the class that owns it,
/// and `run` hands every later access (`begin`, the deadline, the cancel hook, `finish`) to that owner's `queue`. The one read from
/// another thread is the `outcome` guard in `run`'s closures, which also run on that queue.
extension DeadlineExchange: @unchecked Sendable {}

/// One Network.framework query. Safe: every mutable field (`decoder`, `retransmitTimer`, the connection's handlers) is read and
/// written only on its own serial `queue`, which also runs every `NWConnection` callback, timer action and the cancel hook;
/// the remaining properties are `let`.
extension NetworkExchange: @unchecked Sendable {}

/// The URLSession sessions of one transport. Safe: `entries` is touched only on `queue`, which is also the delegate queue of every
/// session the cache creates, and the public entry points (`exchange`, `sessionCount`, `closeAll`) move onto it first. The other
/// properties are `let`.
extension DoHSessionCache: @unchecked Sendable {}

/// One cached URLSession and its delegate callbacks. Safe: it is created on the cache's `queue`, which is the delegate queue of its
/// session, and `active`, `completed`, `refusal` and `idleTimer` are read and written only from the delegate callbacks and the idle
/// timer, which both run on that queue. `session` is set once in `init`.
extension DoHCachedSession: @unchecked Sendable {}

/// One URLSession query. Safe: `attempt`, the delegate callbacks, the deadline and the cancel hook all run on the cache's `queue`,
/// and they are the only code that touches its fields; the properties set in `init` are `let`.
extension DoHURLExchange: @unchecked Sendable {}

/// The DoH connection pool. Safe: `endpoints` and `nextTag` are touched only on `queue`; `exchange` hands its work to `queue`, and
/// `connectionCount` and `closeAll` wait for it with `sync`, which is never called from the queue itself. The other properties
/// are `let`.
extension DoHConnectionPool: @unchecked Sendable {}

/// The connections and waiting requests of one endpoint. Safe: it belongs to a pool and is read and written only on that pool's `queue`.
extension DoHEndpointState: @unchecked Sendable {}

/// One request waiting for or running on a pooled connection. Safe: its fields are touched only on the pool's `queue`; `exchange`
/// and `query` are `let`.
extension DoHPooledRequest: @unchecked Sendable {}

/// One pooled TLS connection with its HTTP/1.1 or HTTP/2 state machine. Safe: the link delivers every event on the pool's `queue`
/// (`start(queue:)`), and the pool, the requests and the idle timer call into the connection only from that queue, so its
/// fields never see two threads. `pool`, `state` and `link` are `let`.
extension DoHPooledConnection: @unchecked Sendable {}

/// The DoT and DoQ connection pool. Safe: `servers` and `nextTag` are touched only on `queue`; `exchange` and `renew` hand their work to
/// `queue`, and `connectionCount` waits for it with `sync`, which is never called from the queue itself. The other properties are `let`.
extension DNSConnectionPool: @unchecked Sendable {}

/// One server of that pool with its questions and connection. Safe: it is read and written only on the pool's `queue`, where its timers
/// and the events of its connection arrive too.
extension DNSPooledServer: @unchecked Sendable {}

/// One question waiting in that pool. Safe: its fields are touched only on the pool's `queue`; `exchange` and `query` are `let`.
extension DNSPooledQuestion: @unchecked Sendable {}

/// One DoT connection. Safe: `handler`, `asked`, `isReceiving` and `decoder` are touched only on the pool's `queue`, on which the pool calls `start`, `ask`
/// and `close` and which also runs every callback of the connection. The other properties are `let`.
extension NWTLSLink: @unchecked Sendable {}

/// One DoQ connection. Safe: `queue`, `handler` and `streams` are touched only on the pool's `queue`, on which the pool calls `start`, `ask`
/// and `close` and which also runs every callback of the group and its streams. The verify block runs elsewhere and only posts to that queue.
extension NWQUICLink: @unchecked Sendable {}
