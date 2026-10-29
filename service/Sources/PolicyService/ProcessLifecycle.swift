import Clocks
import Foundation
import ProcessIdentityBoundary
import PolicyWire
import Synchronization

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
public final class ProcessLifecycleTracker: Sendable {
    private struct Entry {
        var image: ExecutedImage?
        var endedAt: Date?
        var exitStatus: Int32?
        var serial: UInt64
    }
    private struct State {
        var entries: [ProcessInstanceKey: Entry] = [:]
        var serial: UInt64 = 0
        var counters = LifecycleStatistics()
    }
    private let state = Mutex(State())
    private let capacity: Int
    private let clock: any WallClock

    /// `clock` defaults to the live one for the client packages' tests; the daemon passes its own.
    public init(capacity: Int = 65_536, clock: any WallClock = SystemClock()) {
        self.capacity = max(16, capacity)
        self.clock = clock
    }

    public var statistics: LifecycleStatistics {
        state.withLock { state in
            var copy = state.counters
            copy.tracked = state.entries.count
            return copy
        }
    }

    /// Records a batch from the pinned extension. Malformed events (bad token, exec without a path, absurd path) are counted and
    /// skipped; the rest are applied. Time is the service's, never the extension's.
    @discardableResult
    public func ingest(_ batch: ProcessLifecycleBatch) -> Int {
        let now = clock.now()
        return state.withLock { state in
            var accepted = 0
            state.counters.droppedByExtension &+= batch.droppedEvents
            for event in batch.events.prefix(ProcessLifecycleBatch.maximumEvents) {
                guard let key = ProcessInstanceKey(token: event.auditToken) else {
                    state.counters.rejected += 1
                    continue
                }
                state.serial += 1
                switch event.kind {
                case .exec:
                    guard let path = event.path, path.hasPrefix("/"), path.utf8.count <= 4096, (event.cdHash?.count ?? 20) == 20 else {
                        state.counters.rejected += 1
                        continue
                    }
                    var entry = state.entries[key] ?? Entry(image: nil, endedAt: nil, exitStatus: nil, serial: state.serial)
                    entry.image = ExecutedImage(
                        path: path, signingID: event.signingID, teamID: event.teamID, cdHash: event.cdHash,
                        isPlatformBinary: event.isPlatformBinary ?? false, executedAt: now)
                    entry.serial = state.serial
                    state.entries[key] = entry
                    state.counters.execs += 1
                case .exit:
                    var entry = state.entries[key] ?? Entry(image: nil, endedAt: nil, exitStatus: nil, serial: state.serial)
                    entry.endedAt = entry.endedAt ?? now
                    entry.exitStatus = event.exitStatus
                    entry.serial = state.serial
                    state.entries[key] = entry
                    state.counters.exits += 1
                }
                accepted += 1
            }
            if state.entries.count > capacity { Self.evict(&state, capacity: capacity) }
            return accepted
        }
    }

    /// True once an exit event for this exact process instance arrived. nil otherwise: "not seen to end" is not "alive".
    public func hasEnded(_ key: ProcessInstanceKey) -> Bool? { state.withLock { $0.entries[key]?.endedAt == nil ? nil : true } }
    public func hasEnded(instanceID: String) -> Bool? { ProcessInstanceKey(instanceID: instanceID).flatMap(hasEnded) }
    /// The image the kernel reported at exec, for a process instance that is (or was) tracked.
    public func image(for key: ProcessInstanceKey) -> ExecutedImage? { state.withLock { $0.entries[key]?.image } }

    /// Ended entries go first (oldest first), then the oldest others.
    private static func evict(_ state: inout State, capacity: Int) {
        let overflow = state.entries.count - capacity + capacity / 8
        let ordered = state.entries.sorted { lhs, rhs in
            let l = lhs.value.endedAt != nil
            let r = rhs.value.endedAt != nil
            return l != r ? l : lhs.value.serial < rhs.value.serial
        }
        for (key, _) in ordered.prefix(max(0, overflow)) {
            state.entries.removeValue(forKey: key)
            state.counters.evicted += 1
        }
    }
}

/// Uses exit events first and the SecCode check for everything else. Only a definite "ended" comes from the tracker.
public struct LifecycleBackedLiveness: ProcessLivenessChecking {
    public let tracker: ProcessLifecycleTracker
    public let fallback: any ProcessLivenessChecking
    public init(tracker: ProcessLifecycleTracker, fallback: any ProcessLivenessChecking) {
        self.tracker = tracker
        self.fallback = fallback
    }
    public func isAlive(instanceID: String) -> Bool? {
        if tracker.hasEnded(instanceID: instanceID) == true { return false }
        return fallback.isAlive(instanceID: instanceID)
    }
}

// MARK: IPC

private final class LifecycleEndpoint: NSObject, LifecycleRPC, Sendable {
    static let maximumPayloadBytes = 1_048_576
    let tracker: ProcessLifecycleTracker
    let binding: ConnectionBinding
    let onBatch: (@Sendable () -> Void)?
    init(tracker: ProcessLifecycleTracker, binding: ConnectionBinding, onBatch: (@Sendable () -> Void)?) {
        self.tracker = tracker
        self.binding = binding
        self.onBatch = onBatch
    }
    private func bound() -> Bool { binding.holdsForCurrentMessage() }
    func ready(withReply reply: @escaping @Sendable (Bool) -> Void) { reply(bound()) }
    func report(payload: Data, withReply reply: @escaping @Sendable (Bool) -> Void) {
        guard bound(), payload.count <= Self.maximumPayloadBytes, let batch = try? WireCoding.decoder.decode(ProcessLifecycleBatch.self, from: payload),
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
public final class AuthenticatedLifecycleListener: NSObject, NSXPCListenerDelegate, Sendable {
    private let reference: XPCListenerReference
    public var listener: NSXPCListener { reference.listener }
    private let connections: PinnedConnections<Void>
    private let tracker: ProcessLifecycleTracker
    private let onBatch: (@Sendable () -> Void)?
    /// - Parameter onBatch: called after each accepted batch; the daemon uses it to refresh prompt liveness at once.
    public init(listener: NSXPCListener, pin: PeerCodePin, tracker: ProcessLifecycleTracker, onBatch: (@Sendable () -> Void)? = nil) {
        self.reference = XPCListenerReference(listener: listener)
        self.connections = PinnedConnections(role: .lifecycle, pin: pin)
        self.tracker = tracker
        self.onBatch = onBatch
        super.init()
        listener.delegate = self
    }
    public func activate() { connections.activate(listener) }
    public func invalidate() { _ = connections.beginShutdown(listener) }
    public func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let endpoint = LifecycleEndpoint(tracker: tracker, binding: ConnectionBinding(connection), onBatch: onBatch)
        return connections.accept(connection, exported: endpoint, entry: ())
    }
}
