import Foundation
import ProcessIdentityBoundary

// Process lifecycle events from the Endpoint Security system extension (27 October 2026). Original design.
//
// The extension subscribes to ES_EVENT_TYPE_NOTIFY_EXEC and NOTIFY_EXIT and sends batches here over its own pinned
// listener role (`AuthenticatedLifecycleListener`, interface `LifecycleRPC`). The role is separate from the filter
// provider's on purpose: the extension may only report process lifecycle, and the filter extension cannot forge it (a
// forged exit would let a prompt be cancelled). The service uses the events for two things:
//  - ended-process detection: an exit event for (pid, pid version) settles that the process instance is gone,
//    without a SecCode lookup (`LifecycleBackedLiveness`);
//  - identity caching: the kernel-reported signing facts of an executed image (`ProcessLifecycleTracker.identity`).
// Events are hints that can be lost (ES drops notify events under load, the extension's buffer is bounded). Only an
// exit is ever trusted, and only to say "ended"; "alive" always falls back to the SecCode check.

public struct ProcessLifecycleEvent: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case exec, exit }
    public var kind: Kind
    /// The `audit_token_t` of the process image as Endpoint Security reported it. For an exec, the token of the new image.
    public var auditToken: Data
    /// exec: the executable path of the new image.
    public var path: String?
    public var signingID: String?
    public var teamID: String?
    public var cdHash: Data?
    public var isPlatformBinary: Bool?
    public var codeSigningFlags: UInt32?
    /// exit: the raw wait status.
    public var exitStatus: Int32?
    /// Endpoint Security's per-event-type sequence number, to count gaps.
    public var sequence: UInt64?
    public init(
        kind: Kind, auditToken: Data, path: String? = nil, signingID: String? = nil, teamID: String? = nil, cdHash: Data? = nil, isPlatformBinary: Bool? = nil,
        codeSigningFlags: UInt32? = nil, exitStatus: Int32? = nil, sequence: UInt64? = nil
    ) {
        self.kind = kind
        self.auditToken = auditToken
        self.path = path
        self.signingID = signingID
        self.teamID = teamID
        self.cdHash = cdHash
        self.isPlatformBinary = isPlatformBinary
        self.codeSigningFlags = codeSigningFlags
        self.exitStatus = exitStatus
        self.sequence = sequence
    }
}

public struct ProcessLifecycleBatch: Codable, Equatable, Sendable {
    public static let maximumEvents = 512
    public var events: [ProcessLifecycleEvent]
    /// Events the extension had to drop since its last successful batch (full buffer, or a gap in ES sequence numbers).
    public var droppedEvents: UInt64
    public init(events: [ProcessLifecycleEvent], droppedEvents: UInt64 = 0) {
        self.events = events
        self.droppedEvents = droppedEvents
    }
}

/// Process image facts the kernel reported at exec.
public struct ExecutedImage: Equatable, Sendable {
    public var path: String
    public var signingID: String?
    public var teamID: String?
    public var cdHash: Data?
    public var isPlatformBinary: Bool
    public var executedAt: Date
}

public struct LifecycleStatistics: Equatable, Sendable {
    public var execs: UInt64 = 0, exits: UInt64 = 0, rejected: UInt64 = 0, droppedByExtension: UInt64 = 0, tracked: Int = 0, evicted: UInt64 = 0
}

/// (pid, pid version): the part of an audit token that names a process instance. Credentials in a token (euid, session) can change
/// during a process's life, so the full token bytes of a flow and of an exit event may differ; these two fields do not.
public struct ProcessInstanceKey: Hashable, Sendable {
    public let pid: Int32
    public let pidVersion: UInt32
    public init(pid: Int32, pidVersion: UInt32) {
        self.pid = pid
        self.pidVersion = pidVersion
    }
    public init?(token: Data) {
        guard let subject = try? AuditProcessIdentity.inspectToken(token) else { return nil }
        self.init(pid: subject.pid, pidVersion: subject.pidVersion)
    }
    /// From `ProcessIdentity.instanceID` (`audit-token:` + base64).
    public init?(instanceID: String) {
        let prefix = "audit-token:"
        guard instanceID.hasPrefix(prefix), let token = Data(base64Encoded: String(instanceID.dropFirst(prefix.count))) else { return nil }
        self.init(token: token)
    }
}

/// Thread-safe, bounded record of executed and exited process instances. Synchronous so it can answer `ProcessLivenessChecking`.
public final class ProcessLifecycleTracker: @unchecked Sendable {
    private struct Entry {
        var image: ExecutedImage?
        var endedAt: Date?
        var exitStatus: Int32?
        var serial: UInt64
    }
    private let lock = NSLock()
    private let capacity: Int
    private let clock: ServiceClock
    private var entries: [ProcessInstanceKey: Entry] = [:]
    private var serial: UInt64 = 0
    private var counters = LifecycleStatistics()

    public init(capacity: Int = 65_536, clock: @escaping ServiceClock = { Date() }) {
        self.capacity = max(16, capacity)
        self.clock = clock
    }

    public var statistics: LifecycleStatistics {
        lock.lock()
        defer { lock.unlock() }
        var copy = counters
        copy.tracked = entries.count
        return copy
    }

    /// Records a batch from the pinned extension. Malformed events (bad token, exec without a path, absurd path) are counted and
    /// skipped; the rest are applied. Time is the service's, never the extension's.
    @discardableResult
    public func ingest(_ batch: ProcessLifecycleBatch) -> Int {
        let now = clock()
        var accepted = 0
        lock.lock()
        defer { lock.unlock() }
        counters.droppedByExtension &+= batch.droppedEvents
        for event in batch.events.prefix(ProcessLifecycleBatch.maximumEvents) {
            guard let key = ProcessInstanceKey(token: event.auditToken) else {
                counters.rejected += 1
                continue
            }
            serial += 1
            switch event.kind {
            case .exec:
                guard let path = event.path, path.hasPrefix("/"), path.utf8.count <= 4096, (event.cdHash?.count ?? 20) == 20 else {
                    counters.rejected += 1
                    continue
                }
                var entry = entries[key] ?? Entry(image: nil, endedAt: nil, exitStatus: nil, serial: serial)
                entry.image = ExecutedImage(
                    path: path, signingID: event.signingID, teamID: event.teamID, cdHash: event.cdHash,
                    isPlatformBinary: event.isPlatformBinary ?? false, executedAt: now)
                entry.serial = serial
                entries[key] = entry
                counters.execs += 1
            case .exit:
                var entry = entries[key] ?? Entry(image: nil, endedAt: nil, exitStatus: nil, serial: serial)
                entry.endedAt = entry.endedAt ?? now
                entry.exitStatus = event.exitStatus
                entry.serial = serial
                entries[key] = entry
                counters.exits += 1
            }
            accepted += 1
        }
        if entries.count > capacity { evict() }
        return accepted
    }

    /// True once an exit event for this exact process instance arrived. nil otherwise: "not seen to end" is not "alive".
    public func hasEnded(_ key: ProcessInstanceKey) -> Bool? {
        lock.lock()
        defer { lock.unlock() }
        return entries[key]?.endedAt == nil ? nil : true
    }
    public func hasEnded(instanceID: String) -> Bool? { ProcessInstanceKey(instanceID: instanceID).flatMap(hasEnded) }
    /// The image the kernel reported at exec, for a process instance that is (or was) tracked.
    public func image(for key: ProcessInstanceKey) -> ExecutedImage? {
        lock.lock()
        defer { lock.unlock() }
        return entries[key]?.image
    }

    /// Ended entries go first (oldest first), then the oldest others.
    private func evict() {
        let overflow = entries.count - capacity + capacity / 8
        let ordered = entries.sorted { lhs, rhs in
            let l = lhs.value.endedAt != nil
            let r = rhs.value.endedAt != nil
            return l != r ? l : lhs.value.serial < rhs.value.serial
        }
        for (key, _) in ordered.prefix(max(0, overflow)) {
            entries.removeValue(forKey: key)
            counters.evicted += 1
        }
    }
}

/// Uses exit events first and the SecCode check for everything else. Only a definite "ended" comes from the tracker.
public struct LifecycleBackedLiveness: ProcessLivenessChecking {
    public let tracker: ProcessLifecycleTracker
    public let fallback: any ProcessLivenessChecking
    public init(tracker: ProcessLifecycleTracker, fallback: any ProcessLivenessChecking = AuditTokenLiveness()) {
        self.tracker = tracker
        self.fallback = fallback
    }
    public func isAlive(instanceID: String) -> Bool? {
        if tracker.hasEnded(instanceID: instanceID) == true { return false }
        return fallback.isAlive(instanceID: instanceID)
    }
}

// MARK: IPC

/// Interface of the Endpoint Security extension's own listener role. It can report lifecycle events and nothing else.
@objc public protocol LifecycleRPC {
    func ready(withReply reply: @escaping @Sendable (Bool) -> Void)
    /// `ProcessLifecycleBatch` JSON (`ConfigurationWire` coders). Replies with whether the batch was accepted.
    func report(payload: Data, withReply reply: @escaping @Sendable (Bool) -> Void)
}

private final class LifecycleEndpoint: NSObject, LifecycleRPC, @unchecked Sendable {
    static let maximumPayloadBytes = 1_048_576
    let tracker: ProcessLifecycleTracker
    let userID: UInt32
    let sessionID: Int32
    let onBatch: (@Sendable () -> Void)?
    init(tracker: ProcessLifecycleTracker, userID: UInt32, sessionID: Int32, onBatch: (@Sendable () -> Void)?) {
        self.tracker = tracker
        self.userID = userID
        self.sessionID = sessionID
        self.onBatch = onBatch
    }
    private func bound() -> Bool {
        guard let current = NSXPCConnection.current() else { return false }
        return current.effectiveUserIdentifier == userID && current.auditSessionIdentifier == sessionID
    }
    func ready(withReply reply: @escaping @Sendable (Bool) -> Void) { reply(bound()) }
    func report(payload: Data, withReply reply: @escaping @Sendable (Bool) -> Void) {
        guard bound(), payload.count <= Self.maximumPayloadBytes, let batch = try? ConfigurationWire.decoder.decode(ProcessLifecycleBatch.self, from: payload),
            batch.events.count <= ProcessLifecycleBatch.maximumEvents
        else {
            reply(false)
            return
        }
        tracker.ingest(batch)
        onBatch?()
        reply(true)
    }
}

/// Separately pinned role for the Endpoint Security extension. Pin it to the extension's own identity, never to the filter's.
public final class AuthenticatedLifecycleListener: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    public let listener: NSXPCListener
    private let pin: PeerCodePin
    private let tracker: ProcessLifecycleTracker
    private let onBatch: (@Sendable () -> Void)?
    private let lock = NSLock()
    private var stopping = false
    private var connections: [ObjectIdentifier: NSXPCConnection] = [:]
    /// - Parameter onBatch: called after each accepted batch; the daemon uses it to refresh prompt liveness at once.
    public init(listener: NSXPCListener, pin: PeerCodePin, tracker: ProcessLifecycleTracker, onBatch: (@Sendable () -> Void)? = nil) {
        self.listener = listener
        self.pin = pin
        self.tracker = tracker
        self.onBatch = onBatch
        super.init()
        listener.delegate = self
    }
    public func activate() {
        lock.lock()
        defer { lock.unlock() }
        guard !stopping else { return }
        listener.activate()
    }
    public func invalidate() {
        lock.lock()
        stopping = true
        let all = Array(connections.values)
        lock.unlock()
        listener.invalidate()
        for connection in all { connection.invalidate() }
    }
    public func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let id = ObjectIdentifier(connection)
        lock.lock()
        guard !stopping else {
            lock.unlock()
            return false
        }
        connections[id] = connection
        connection.setCodeSigningRequirement(pin.requirement)
        connection.exportedInterface = NSXPCInterface(with: LifecycleRPC.self)
        connection.exportedObject = LifecycleEndpoint(
            tracker: tracker, userID: connection.effectiveUserIdentifier, sessionID: connection.auditSessionIdentifier, onBatch: onBatch)
        connection.invalidationHandler = { [weak self] in
            self?.lock.lock()
            self?.connections.removeValue(forKey: id)
            self?.lock.unlock()
        }
        connection.interruptionHandler = { [weak connection] in connection?.invalidate() }
        connection.resume()
        lock.unlock()
        return true
    }
}
