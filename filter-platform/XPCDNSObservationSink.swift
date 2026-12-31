import Clocks
import Foundation
import Synchronization
import Network
import PolicyCore
import PolicyWire
import ProcessIdentityBoundary
import DNSProxyCore

// MARK: Attribution transport

/// The DNS proxy's channel to the policy service's provider-role endpoint (SRP-PLAT-02): one lazily connected, code-pinned
/// connection, its `ready` handshake, and one `call` with a deadline that every request kind uses. The connection is code-pinned
/// exactly like the filter bridge's. Unlike filter decisions, every request here is advisory, so the channel connects lazily, never
/// blocks DNS beyond its own deadline, connects again at once after a loss and then after growing pauses (`ReconnectBackoff`), and never
/// replays an old request: what an unavailable service missed, the filter tells the next one (`RecentAnswers`). The request kinds are in
/// XPCDNSServiceRoles.swift.
final class XPCDNSObservationSink: DNSServiceChannel {
    private enum Destination { case service(String), endpoint(XPCEndpointReference) }
    private struct State {
        var connection: XPCConnectionReference?
        var readyConnection: ObjectIdentifier?
        var handshaking = false
        /// Requests that came while the handshake ran. They go out after it.
        var waiting: [CheckedContinuation<XPCConnectionReference?, Never>] = []
        var backoff = ReconnectBackoff()
        var nextAttempt = -TimeInterval.infinity
        var invalidated = false
    }
    private let destination: Destination
    private let pin: PeerCodePin
    private let requestTimeout: TimeInterval
    /// Deadline of the active-profile poll. Longer than an observation's: nothing waits on it.
    var profileTimeout: TimeInterval { max(requestTimeout, 1) }
    /// The longest pause between two attempts, below the filter's: an attempt here ends at the request timeout, so it does not notice by
    /// itself that the service listens again.
    static let maximumRetryPause: TimeInterval = 2
    /// Times the call deadlines and the pause before a reconnect (`nextAttempt` is an uptime).
    let clock: any WallClock
    /// Takes every answer, also while the service is away.
    let answers: RecentAnswers
    private let state = Mutex(State())

    init(
        serviceName: String, daemonPin: PeerCodePin, requestTimeout: TimeInterval = 0.2, clock: any WallClock = SystemClock(),
        answers: RecentAnswers = RecentAnswers()
    ) throws {
        guard !serviceName.isEmpty,
            serviceName.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46].contains($0) }),
            requestTimeout > 0
        else { throw DNSProxyError.invalidBundleConfiguration }
        destination = .service(serviceName)
        pin = daemonPin
        self.requestTimeout = requestTimeout
        self.clock = clock
        self.answers = answers
    }
    /// Anonymous endpoints allow a real local transport test without a launchd service.
    init(
        endpoint: NSXPCListenerEndpoint, daemonPin: PeerCodePin, requestTimeout: TimeInterval = 0.2, clock: any WallClock = SystemClock(),
        answers: RecentAnswers = RecentAnswers()
    ) {
        destination = .endpoint(XPCEndpointReference(endpoint: endpoint))
        pin = daemonPin
        self.requestTimeout = requestTimeout
        self.clock = clock
        self.answers = answers
    }

    func invalidate() {
        let (old, waiting) = state.withLock { state -> (XPCConnectionReference?, [CheckedContinuation<XPCConnectionReference?, Never>]) in
            state.invalidated = true
            defer { state.connection = nil }
            return (state.connection, Self.endHandshake(&state))
        }
        for request in waiting { request.resume(returning: nil) }
        old?.connection.invalidate()
    }

    /// One request on the shared pinned connection: the handshake if it is still needed, then `send`, answered within `timeout`.
    /// nil on any failure, deadline or error string.
    func call(timeout: TimeInterval, tolerance: TimeInterval = 0, _ send: (any ProviderRPC, @escaping @Sendable (Data?, String?) -> Void) -> Void) async
        -> Data?
    {
        guard let connection = await connectionAfterHandshake() else { return nil }
        let answer: (Data?, String?) = await withCheckedContinuation { continuation in
            let gate = ReplyGate<(Data?, String?)>(continuation)
            guard let proxy = proxy(connection, onError: { gate.finish((nil, "transport")) }) else {
                gate.finish((nil, "proxy"))
                return
            }
            gate.expire(after: timeout, tolerance: tolerance, clock: clock, with: (nil, "timeout"))
            send(proxy) { gate.finish(($0, $1)) }
        }
        guard answer.1 == nil else { return nil }
        return answer.0
    }

    /// One request whose reply is a yes or no (`ready`, `observeDNS`), answered within the request timeout; false on any failure.
    func exchange(_ connection: XPCConnectionReference, _ send: (any ProviderRPC, @escaping @Sendable (Bool) -> Void) -> Void) async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let gate = ReplyGate<Bool>(continuation)
            guard let proxy = proxy(connection, onError: { gate.finish(false) }) else {
                gate.finish(false)
                return
            }
            gate.expire(after: requestTimeout, clock: clock, with: false)
            send(proxy) { gate.finish($0) }
        }
    }

    /// The live connection once its first `ready` round trip has succeeded, or nil. DNS bytes are sent only after the pinned peer
    /// has answered `ready`: a reply is accepted only from a peer meeting the code requirement, whereas a request may be delivered
    /// before the requirement is enforced (observed with anonymous listeners in the tests). A failed handshake drops the connection.
    func connectionAfterHandshake() async -> XPCConnectionReference? {
        let connection: XPCConnectionReference
        switch activeConnection() {
        case .none: return nil
        case .ready(let ready): return ready
        case .handshaking: return await connectionOfRunningHandshake()
        case .new(let created): connection = created
        }
        let ready = await exchange(connection) { $0.ready(withReply: $1) }
        finishHandshake(connection, succeeded: ready)
        guard ready else {
            drop(connection)
            return nil
        }
        return connection
    }
    /// The connection once the handshake another request makes has succeeded, or nil. That one ends within the request timeout.
    private func connectionOfRunningHandshake() async -> XPCConnectionReference? {
        await withCheckedContinuation { request in
            let isOver = state.withLock { state -> Bool in
                if state.handshaking { state.waiting.append(request) }
                return !state.handshaking
            }
            guard isOver else { return }
            guard case .ready(let connection) = activeConnection(startsNew: false) else { return request.resume(returning: nil) }
            request.resume(returning: connection)
        }
    }

    /// A proxy whose error handler drops the connection and then runs `onError`.
    private func proxy(_ connection: XPCConnectionReference, onError: @escaping @Sendable () -> Void) -> (any ProviderRPC)? {
        let failed = WeakXPCConnection(connection.connection)
        return connection.connection.remoteObjectProxyWithErrorHandler({ [weak self] _ in
            if let self, let connection = failed.connection { self.drop(XPCConnectionReference(connection: connection)) }
            onError()
        }) as? ProviderRPC
    }

    private func finishHandshake(_ connection: XPCConnectionReference, succeeded: Bool) {
        // A connection that was dropped meanwhile has let its requests go already.
        let waiting = state.withLock { state -> [CheckedContinuation<XPCConnectionReference?, Never>] in
            guard state.connection?.connection === connection.connection else { return [] }
            if succeeded {
                state.readyConnection = ObjectIdentifier(connection.connection)
                state.backoff.connected(at: clock.uptime())
            }
            return Self.endHandshake(&state)
        }
        for request in waiting { request.resume(returning: succeeded ? connection : nil) }
    }
    /// Returns the requests that waited for it.
    private static func endHandshake(_ state: inout State) -> [CheckedContinuation<XPCConnectionReference?, Never>] {
        defer {
            state.handshaking = false
            state.waiting = []
        }
        return state.waiting
    }

    private enum Link { case none, ready(XPCConnectionReference), handshaking, new(XPCConnectionReference) }
    /// The live connection, or a new one that needs its first `ready` round trip. Only one handshake runs at a time.
    /// - Parameter startsNew: false for a request that waited for a handshake already.
    private func activeConnection(startsNew: Bool = true) -> Link {
        state.withLock { state in
            guard !state.invalidated else { return .none }
            if let connection = state.connection {
                return state.readyConnection == ObjectIdentifier(connection.connection) ? .ready(connection) : .handshaking
            }
            guard startsNew, clock.uptime() >= state.nextAttempt else { return .none }
            let created = XPCConnectionReference(connection: makeConnection())
            state.connection = created
            state.readyConnection = nil
            state.handshaking = true
            created.connection.resume()
            return .new(created)
        }
    }
    /// A configured, not yet resumed connection to the service. Runs under the state lock.
    private func makeConnection() -> NSXPCConnection {
        let created: NSXPCConnection
        switch destination {
        case .service(let name): created = NSXPCConnection(machServiceName: name, options: .privileged)
        case .endpoint(let endpoint): created = NSXPCConnection(listenerEndpoint: endpoint.endpoint)
        }
        created.setCodeSigningRequirement(pin.requirement)
        created.remoteObjectInterface = NSXPCInterface(with: ProviderRPC.self)
        let failed = WeakXPCConnection(created)
        created.invalidationHandler = { [weak self] in if let self, let created = failed.connection { self.drop(XPCConnectionReference(connection: created)) } }
        created.interruptionHandler = { [weak self] in if let self, let created = failed.connection { self.drop(XPCConnectionReference(connection: created)) } }
        return created
    }
    private func drop(_ failed: XPCConnectionReference) {
        let waiting = state.withLock { state -> [CheckedContinuation<XPCConnectionReference?, Never>] in
            guard state.connection?.connection === failed.connection else { return [] }
            state.connection = nil
            state.readyConnection = nil
            let now = clock.uptime()
            _ = state.backoff.lost(at: now)
            state.nextAttempt = now + min(state.backoff.nextPause(), Self.maximumRetryPause)
            return Self.endHandshake(&state)
        }
        for request in waiting { request.resume(returning: nil) }
        failed.connection.invalidate()
    }
}

/// The one reply an XPC call resumes with: the peer's answer, the error handler's, or the deadline's, whichever comes first.
final class ReplyGate<Value: Sendable>: Sendable {
    private struct State {
        var continuation: CheckedContinuation<Value, Never>?
        var timer: Task<Void, Never>?
    }
    private let state: Mutex<State>
    init(_ continuation: CheckedContinuation<Value, Never>) { state = Mutex(State(continuation: continuation)) }
    func finish(_ value: Value) {
        let (current, pendingTimer) = state.withLock { state -> (CheckedContinuation<Value, Never>?, Task<Void, Never>?) in
            defer {
                state.continuation = nil
                state.timer = nil
            }
            return (state.continuation, state.timer)
        }
        pendingTimer?.cancel()
        current?.resume(returning: value)
    }
    /// Finishes with `value` once `seconds` of elapsed time have passed on `clock`, unless the gate finished before.
    func expire(after seconds: TimeInterval, tolerance: TimeInterval = 0, clock: any WallClock, with value: Value) {
        let deadline = clock.uptime() + seconds
        let task = Task { [self] in
            do { try await clock.sleep(untilUptime: deadline, tolerance: tolerance) } catch { return }
            finish(value)
        }
        state.withLock { state in
            if state.continuation == nil { task.cancel() } else { state.timer = task }
        }
    }
}
