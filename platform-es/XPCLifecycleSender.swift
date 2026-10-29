import Clocks
import Foundation
import Synchronization
import PolicyWire

/// Sends batches to the policy service's lifecycle role. Same discipline as the filter's and the DNS proxy's channels: an explicit Mach
/// service name and a mandatory code pin of the daemon before the connection resumes; nothing is sent before the pinned peer has answered
/// `ready`; finite deadlines; reconnect with a pause. A refused or failed batch is reported as false and the relay keeps the events.
final class XPCLifecycleSender: ProcessLifecycleSender {
    enum SenderError: Error, Equatable { case invalidBundleConfiguration, invalidServiceName }
    private enum Destination { case service(String), endpoint(XPCEndpointReference) }
    private struct State {
        var connection: XPCConnectionReference?
        var readyConnection: ObjectIdentifier?
        var nextAttempt = -TimeInterval.infinity
        var invalidated = false
    }
    private let destination: Destination
    private let pin: PeerCodePin
    private let requestTimeout: TimeInterval
    private let retryInterval: TimeInterval
    /// Times the call deadline and the pause before a reconnect (`nextAttempt` is an uptime).
    private let clock: any WallClock
    private let state = Mutex(State())

    init(
        serviceName: String, servicePin: PeerCodePin, requestTimeout: TimeInterval = 2, retryInterval: TimeInterval = 2, clock: any WallClock = SystemClock()
    ) throws {
        guard !serviceName.isEmpty,
            serviceName.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46].contains($0) }),
            requestTimeout > 0, retryInterval >= 0
        else { throw SenderError.invalidServiceName }
        destination = .service(serviceName)
        pin = servicePin
        self.requestTimeout = requestTimeout
        self.retryInterval = retryInterval
        self.clock = clock
    }
    /// Anonymous endpoints allow a real local transport test without launchd.
    init(
        endpoint: NSXPCListenerEndpoint, servicePin: PeerCodePin, requestTimeout: TimeInterval = 2, retryInterval: TimeInterval = 2,
        clock: any WallClock = SystemClock()
    ) {
        destination = .endpoint(XPCEndpointReference(endpoint: endpoint))
        pin = servicePin
        self.requestTimeout = requestTimeout
        self.retryInterval = retryInterval
        self.clock = clock
    }
    /// Service name and daemon identity come from the extension's signed Info.plist; absent metadata refuses startup.
    static func fromBundle(_ bundle: Bundle = .main, clock: any WallClock) throws -> XPCLifecycleSender {
        guard let service = bundle.object(forInfoDictionaryKey: "OpenConnectionLifecycleServiceName") as? String,
            let team = bundle.object(forInfoDictionaryKey: "OpenConnectionPolicyTeamIdentifier") as? String,
            let identifier = bundle.object(forInfoDictionaryKey: "OpenConnectionPolicyBundleIdentifier") as? String
        else { throw SenderError.invalidBundleConfiguration }
        return try XPCLifecycleSender(serviceName: service, servicePin: .developer(team: team, bundleIdentifier: identifier), clock: clock)
    }

    func invalidate() {
        let old = state.withLock { state -> XPCConnectionReference? in
            state.invalidated = true
            defer { state.connection = nil }
            return state.connection
        }
        old?.connection.invalidate()
    }

    func send(_ batch: ProcessLifecycleBatch) async -> Bool {
        guard let payload = try? WireCoding.encoder.encode(batch), payload.count <= 1_048_576, let (connection, needsHandshake) = activeConnection()
        else { return false }
        if needsHandshake {
            let ready = await call(connection) { $0.ready(withReply: $1) }
            finishHandshake(connection, succeeded: ready)
            guard ready else {
                drop(connection)
                return false
            }
        }
        return await call(connection) { $0.report(payload: payload, withReply: $1) }
    }

    private func call(_ connection: XPCConnectionReference, _ send: (any LifecycleRPC, @escaping @Sendable (Bool) -> Void) -> Void) async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let gate = Gate(continuation)
            let failed = WeakXPCConnection(connection.connection)
            guard
                let proxy = connection.connection.remoteObjectProxyWithErrorHandler({ [weak self] _ in
                    if let self, let connection = failed.connection { self.drop(XPCConnectionReference(connection: connection)) }
                    gate.finish(false)
                }) as? LifecycleRPC
            else {
                gate.finish(false)
                return
            }
            gate.expire(after: requestTimeout, clock: clock)
            send(proxy) { gate.finish($0) }
        }
    }
    private func finishHandshake(_ connection: XPCConnectionReference, succeeded: Bool) {
        state.withLock { state in
            if succeeded, state.connection?.connection === connection.connection { state.readyConnection = ObjectIdentifier(connection.connection) }
        }
    }
    private func activeConnection() -> (XPCConnectionReference, Bool)? {
        state.withLock { state in
            guard !state.invalidated else { return nil }
            if let connection = state.connection { return (connection, state.readyConnection != ObjectIdentifier(connection.connection)) }
            guard clock.uptime() >= state.nextAttempt else { return nil }
            let created = XPCConnectionReference(connection: makeConnection())
            state.connection = created
            state.readyConnection = nil
            created.connection.resume()
            return (created, true)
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
        created.remoteObjectInterface = NSXPCInterface(with: LifecycleRPC.self)
        let failed = WeakXPCConnection(created)
        created.invalidationHandler = { [weak self] in if let self, let created = failed.connection { self.drop(XPCConnectionReference(connection: created)) } }
        created.interruptionHandler = { [weak self] in if let self, let created = failed.connection { self.drop(XPCConnectionReference(connection: created)) } }
        return created
    }
    private func drop(_ failed: XPCConnectionReference) {
        state.withLock { state in
            guard state.connection?.connection === failed.connection else { return }
            state.connection = nil
            state.readyConnection = nil
            state.nextAttempt = clock.uptime() + retryInterval
        }
        failed.connection.invalidate()
    }
    /// The one reply a call resumes with: the peer's answer, the error handler's false, or the deadline's false.
    private final class Gate: Sendable {
        private struct State {
            var continuation: CheckedContinuation<Bool, Never>?
            var timer: Task<Void, Never>?
        }
        private let state: Mutex<State>
        init(_ continuation: CheckedContinuation<Bool, Never>) { state = Mutex(State(continuation: continuation)) }
        func finish(_ value: Bool) {
            let (current, pendingTimer) = state.withLock { state -> (CheckedContinuation<Bool, Never>?, Task<Void, Never>?) in
                defer {
                    state.continuation = nil
                    state.timer = nil
                }
                return (state.continuation, state.timer)
            }
            pendingTimer?.cancel()
            current?.resume(returning: value)
        }
        /// Finishes with false once `seconds` of elapsed time have passed on `clock`, unless the gate finished before.
        func expire(after seconds: TimeInterval, clock: any WallClock) {
            let deadline = clock.uptime() + seconds
            let task = Task { [self] in
                do { try await clock.sleep(untilUptime: deadline) } catch { return }
                finish(false)
            }
            state.withLock { state in
                if state.continuation == nil { task.cancel() } else { state.timer = task }
            }
        }
    }
}
