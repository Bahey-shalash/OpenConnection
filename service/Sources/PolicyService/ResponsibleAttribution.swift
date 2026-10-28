import Foundation
import ProcessIdentityBoundary

/// Decides who is the primary program and who is the "via" helper when the kernel reports one token for both
/// (WebKit networking, ssh spawned by an editor, XPC services): the responsible app becomes primary, the socket owner the helper.
enum ResponsibleAttribution {
    typealias Lookup = @Sendable (Data) -> ResolvedProcessIdentity?
    private static let override = LockedLookup()
    private final class LockedLookup: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Lookup?
        func get() -> Lookup? {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
        func set(_ new: Lookup?) {
            lock.lock()
            value = new
            lock.unlock()
        }
    }
    /// Production lookup: the kernel's responsibility record. Tests that feed the test runner's own token through the real
    /// resolver disable it, because the runner's responsible process (Xcode, a terminal) would otherwise become primary.
    static let live: Lookup = { (override.get() ?? { ResponsibleProcess.identity(forAuditToken: $0) })($0) }
    static func setLookupForTesting(_ lookup: Lookup?) { override.set(lookup) }

    /// The responsible identity worth promoting, or nil. Rejects the socket owner itself (pid or instance) and any process
    /// running the same executable; both would only relabel a flow as "X via X". A responsible without a usable absolute
    /// path is dropped rather than failing the flow.
    static func promoted(socketOwner: ResolvedProcessIdentity, responsible: ResolvedProcessIdentity?) -> ResolvedProcessIdentity? {
        guard let responsible, let path = responsible.executablePath, path.hasPrefix("/"),
            responsible.subject.pid > 1, responsible.subject.pid != socketOwner.subject.pid,
            responsible.subject.instanceID != socketOwner.subject.instanceID,
            let ownerPath = socketOwner.executablePath, path != ownerPath
        else { return nil }
        return responsible
    }
}
