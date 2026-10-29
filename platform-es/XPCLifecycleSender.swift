import Clocks
import Foundation
import PolicyWire

/// Sends batches to the policy service's lifecycle role. Same discipline as the filter's and the DNS proxy's channels: an explicit Mach
/// service name and a mandatory code pin of the daemon before the connection resumes; nothing is sent before the pinned peer has answered
/// `ready`; finite deadlines; reconnect with a pause. A refused or failed batch is reported as false and the relay keeps the events.
final class XPCLifecycleSender: ProcessLifecycleSender, @unchecked Sendable {
    enum SenderError: Error, Equatable { case invalidBundleConfiguration, invalidServiceName }
    private enum Destination { case service(String), endpoint(NSXPCListenerEndpoint) }
    private let destination: Destination
    private let pin: PeerCodePin
    private let requestTimeout: TimeInterval
    private let retryInterval: TimeInterval
    /// Times the call deadline and the pause before a reconnect (`nextAttempt` is an uptime).
    private let clock: any WallClock
    private let lock = NSLock()
    private var connection: NSXPCConnection?
    private var readyConnection: ObjectIdentifier?
    private var nextAttempt = -TimeInterval.infinity
    private var invalidated = false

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
        destination = .endpoint(endpoint)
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
        lock.lock()
        invalidated = true
        let old = connection
        connection = nil
        lock.unlock()
        old?.invalidate()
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

    private func call(_ connection: NSXPCConnection, _ send: (any LifecycleRPC, @escaping @Sendable (Bool) -> Void) -> Void) async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let gate = Gate(continuation)
            guard
                let proxy = connection.remoteObjectProxyWithErrorHandler({ [weak self, weak connection] _ in
                    if let self, let connection { self.drop(connection) }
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
    private func finishHandshake(_ connection: NSXPCConnection, succeeded: Bool) {
        lock.lock()
        defer { lock.unlock() }
        if succeeded, self.connection === connection { readyConnection = ObjectIdentifier(connection) }
    }
    private func activeConnection() -> (NSXPCConnection, Bool)? {
        lock.lock()
        defer { lock.unlock() }
        guard !invalidated else { return nil }
        if let connection { return (connection, readyConnection != ObjectIdentifier(connection)) }
        guard clock.uptime() >= nextAttempt else { return nil }
        let created: NSXPCConnection
        switch destination {
        case .service(let name): created = NSXPCConnection(machServiceName: name, options: .privileged)
        case .endpoint(let endpoint): created = NSXPCConnection(listenerEndpoint: endpoint)
        }
        created.setCodeSigningRequirement(pin.requirement)
        created.remoteObjectInterface = NSXPCInterface(with: LifecycleRPC.self)
        created.invalidationHandler = { [weak self, weak created] in if let self, let created { self.drop(created) } }
        created.interruptionHandler = { [weak self, weak created] in if let self, let created { self.drop(created) } }
        connection = created
        readyConnection = nil
        created.resume()
        return (created, true)
    }
    private func drop(_ failed: NSXPCConnection) {
        lock.lock()
        if connection === failed {
            connection = nil
            readyConnection = nil
            nextAttempt = clock.uptime() + retryInterval
        }
        lock.unlock()
        failed.invalidate()
    }
    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Bool, Never>?
        private var timer: Task<Void, Never>?
        init(_ continuation: CheckedContinuation<Bool, Never>) { self.continuation = continuation }
        func finish(_ value: Bool) {
            lock.lock()
            let current = continuation
            continuation = nil
            let pendingTimer = timer
            timer = nil
            lock.unlock()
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
            lock.lock()
            if continuation == nil { task.cancel() } else { timer = task }
            lock.unlock()
        }
    }
}
