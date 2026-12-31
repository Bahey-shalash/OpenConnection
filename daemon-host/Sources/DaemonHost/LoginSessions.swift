import Clocks
import Foundation
import PolicyService
import PolicyWire
import Synchronization
import SystemConfiguration

public protocol LoginSessionSource: Sendable {
    /// Reports who is logged in once before it returns, and again whenever someone logs in or out, from any queue; nil when macOS does not say.
    /// Calling `start` again replaces the handler.
    func start(_ handler: @escaping @Sendable (Set<UInt32>?) -> Void)
    func cancel()
}

/// The login sessions macOS lists in its dynamic store, those behind a fast user switch too. It notifies about each change, so nothing polls.
public final class SystemLoginSessions: LoginSessionSource {
    private static let key = "State:/Users/ConsoleUser"
    private let watch = Mutex<DynamicStoreWatch?>(nil)
    private let queue = DispatchQueue(label: "local.openconnection.login-sessions")
    public init() {}

    public func start(_ handler: @escaping @Sendable (Set<UInt32>?) -> Void) {
        cancel()
        let isWatching = watch.withLock {
            $0 = DynamicStoreWatch(patterns: [Self.key], queue: queue, failure: "Logins cannot be followed") { handler(Self.people()) }
            return $0 != nil
        }
        // Who is logged in now would never be corrected.
        guard isWatching else { return handler(nil) }
        // On the queue of the notifications, so that this first report cannot overtake one of them.
        queue.sync { handler(Self.people()) }
    }
    public func cancel() { watch.withLock { $0 = nil } }

    private static func people() -> Set<UInt32>? {
        guard let value = SCDynamicStoreCopyValue(nil, key as CFString) else { return SCError() == kSCStatusNoKey ? [] : nil }
        return people(in: value)
    }
    /// The people of `value`, what the dynamic store has under `key`; nil when it lists no sessions.
    static func people(in value: Any) -> Set<UInt32>? {
        guard let sessions = (value as? [String: Any])?["SessionInfo"] as? [[String: Any]] else { return nil }
        return Set(sessions.compactMap { ($0["kCGSSessionUserIDKey"] as? NSNumber)?.uint32Value })
    }
}

/// Tells the service who is logged in: the Focus of anyone else does not count for macOS's own services.
final class LoginSessionFollower: HostService {
    private let source: any LoginSessionSource
    private let configuration: ConfigurationService
    private let loop: ScheduledLoop

    init(source: any LoginSessionSource, configuration: ConfigurationService, clock: any WallClock) {
        self.source = source
        self.configuration = configuration
        loop = ScheduledLoop(clock: clock)
    }

    func start() {
        // Only the latest counts, and in order.
        let (reports, report) = AsyncStream.makeStream(of: Set<UInt32>?.self, bufferingPolicy: .bufferingNewest(1))
        source.start { report.yield($0) }
        loop.start { [configuration] in for await people in reports { await configuration.loginsChanged(people) } }
    }
    func stop() async {
        source.cancel()
        await loop.stop()
    }
}
