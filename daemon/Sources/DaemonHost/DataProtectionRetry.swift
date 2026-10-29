import Clocks
import FileSystemPort
import Foundation
import PolicyWire

/// The stores write with `.completeFileProtectionUnlessOpen`. Before the first unlock after a restart the root daemon may be refused a
/// read of such a file (EPERM, shown by Foundation as "you don't have permission to view", `NSFileReadNoPermissionError`). That is not a
/// damaged store: nothing is wrong with the data, it only cannot be read yet. Startup waits and tries again instead of ending the
/// process, which would only make launchd start it over every few seconds and leave the filter without a policy host meanwhile.
/// Every other error still ends startup at once; no store is changed by a failed read.
public enum DataProtectionRetry {
    /// First wait, doubled after every attempt up to `maximumDelay` (seconds).
    public static let initialDelay: TimeInterval = 2
    public static let maximumDelay: TimeInterval = 30

    /// True for a read refused with EPERM (or the Cocoa read-permission error that carries it, or has no cause given), and for a read
    /// through the file-system port that was refused (`FileSystemError.permissionDenied`, which does not tell EPERM from EACCES; a root
    /// daemon is not refused for want of permission bits, so it is the data-protection case).
    public static func isUnreadableUntilUnlock(_ error: Error) -> Bool {
        if case .permissionDenied? = error as? FileSystemError { return true }
        let ns = error as NSError
        if ns.domain == NSPOSIXErrorDomain { return ns.code == Int(EPERM) }
        guard ns.domain == NSCocoaErrorDomain, ns.code == NSFileReadNoPermissionError else { return false }
        guard let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError else { return true }
        return underlying.domain == NSPOSIXErrorDomain && underlying.code == Int(EPERM)
    }

    /// `run(sleep:)` with pauses of elapsed time on `clock`.
    public static func run<T: Sendable>(
        clock: any WallClock,
        onWait: @Sendable (_ attempt: Int, _ delay: TimeInterval) -> Void = { attempt, delay in
            Log.notice(.config, "Stored data is not readable yet (before first unlock?); retrying in \(Int(delay)) s (attempt \(attempt))")
        },
        _ operation: @Sendable () async throws -> T
    ) async throws -> T {
        try await run(sleep: { try await clock.sleep(for: $0) }, onWait: onWait, operation)
    }

    /// Runs `operation`, repeating it after a pause while it fails with `isUnreadableUntilUnlock`. `sleep` waits the given seconds.
    public static func run<T: Sendable>(
        sleep: @Sendable (TimeInterval) async throws -> Void,
        onWait: @Sendable (_ attempt: Int, _ delay: TimeInterval) -> Void = { attempt, delay in
            Log.notice(.config, "Stored data is not readable yet (before first unlock?); retrying in \(Int(delay)) s (attempt \(attempt))")
        },
        _ operation: @Sendable () async throws -> T
    ) async throws -> T {
        var delay = initialDelay
        var attempt = 0
        while true {
            do { return try await operation() } catch {
                guard isUnreadableUntilUnlock(error) else { throw error }
                attempt += 1
                onWait(attempt, delay)
                try await sleep(delay)
                delay = min(delay * 2, maximumDelay)
            }
        }
    }
}
