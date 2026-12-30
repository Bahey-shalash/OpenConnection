import Clocks
import Foundation
import Synchronization

/// Remembers who a running process is, so that a program that opens many connections has its signature checked once and not every time
/// (it was about 60% of the service's work for a new connection).
///
/// An answer belongs to one process instance: the full audit token, whose pid version changes with every new process and every `exec`. It
/// is used again only while the kernel, asked each time, says that this instance still runs, that its code is still valid (`CS_VALID`, which
/// the kernel clears when a page was modified), that none of its code flags changed (such as a debugger that was attached) and that its
/// executable is still at the same path. Anything else, and every answer older than `timeToLive`, goes through the full check. Only a
/// signature that passed is remembered.
///
/// The path a process instance had at its last full check is kept apart and longer (`lastKnownPath`): it is all that is left to judge a
/// program by once it has deleted its own file.
public final class RememberingIdentityResolver: ProcessIdentityResolving, Sendable {
    /// `CS_VALID` (kern/cs_blobs.h).
    private static let validFlag: UInt32 = 0x1

    private struct KernelState: Equatable {
        let status: UInt32
        let path: String
    }
    private struct Entry {
        let identity: ResolvedProcessIdentity
        let state: KernelState
        let checkedAt: Date
    }

    private let checking: any ProcessIdentityResolving
    private let kernel: any CodeSigningInspecting
    private let timeToLive: TimeInterval
    private let capacity: Int
    private let clock: any WallClock
    private let entries = Mutex<[Data: Entry]>([:])
    private let paths = Mutex<[Data: String]>([:])
    private var pathCapacity: Int { capacity * 4 }

    /// `checking` makes the full check; `kernel` answers the short questions.
    public init(
        checking: any ProcessIdentityResolving, kernel: any CodeSigningInspecting, timeToLive: TimeInterval = 60, capacity: Int = 512, clock: any WallClock
    ) {
        self.checking = checking
        self.kernel = kernel
        self.timeToLive = timeToLive
        self.capacity = max(1, capacity)
        self.clock = clock
    }

    public func resolve(auditToken: Data) throws(IdentityResolutionError) -> ResolvedProcessIdentity {
        // Read before the full check: a change during it makes the next answer differ, never this one look current.
        let state = kernelState(auditToken)
        let now = clock.now()
        if let state, let hit = entries.withLock({ $0[auditToken] }), hit.state == state, isFresh(hit, now) { return hit.identity }
        let identity = try checking.resolve(auditToken: auditToken)
        if let path = identity.executablePath { remember(path: path, of: auditToken) }
        if let state, identity.signature.validity == .valid, identity.signature.metadataValidatedAgainstRunningCode {
            remember(Entry(identity: identity, state: state, checkedAt: now), for: auditToken)
        } else {
            entries.withLock { _ = $0.removeValue(forKey: auditToken) }
        }
        return identity
    }

    public func lastKnownPath(auditToken: Data) -> String? {
        paths.withLock { $0[auditToken] } ?? checking.lastKnownPath(auditToken: auditToken)
    }

    /// A full memory first lets go of the processes that ended. When all of them still run it starts afresh.
    private func remember(path: String, of auditToken: Data) {
        paths.withLock { paths in
            if paths.count >= pathCapacity, paths[auditToken] == nil {
                paths = paths.filter { kernel.kernelCodeStatus(auditToken: $0.key) != nil }
                if paths.count >= pathCapacity { paths.removeAll() }
            }
            paths[auditToken] = path
        }
    }

    /// Nil when the process is gone, its code is no longer valid or its path is unknown: then nothing is remembered or reused.
    private func kernelState(_ auditToken: Data) -> KernelState? {
        guard let status = kernel.kernelCodeStatus(auditToken: auditToken), status & Self.validFlag != 0,
            let path = kernel.kernelExecutablePath(auditToken: auditToken)
        else { return nil }
        return KernelState(status: status, path: path)
    }

    /// A clock that was set back makes an answer old, not eternal.
    private func isFresh(_ entry: Entry, _ now: Date) -> Bool { (0..<timeToLive).contains(now.timeIntervalSince(entry.checkedAt)) }

    private func remember(_ entry: Entry, for auditToken: Data) {
        entries.withLock { entries in
            if entries.count >= capacity, entries[auditToken] == nil {
                entries = entries.filter { isFresh($0.value, entry.checkedAt) }
                if entries.count >= capacity { entries.removeAll() }
            }
            entries[auditToken] = entry
        }
    }
}
