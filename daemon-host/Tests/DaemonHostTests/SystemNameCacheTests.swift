import Foundation
import Synchronization
import Testing

@testable import DaemonHost

/// Which process is told to forget macOS's looked-up names. Reads the real process list, signals nothing.
struct SystemNameCacheTests {
    private final class Signals: Sendable { let sent = Mutex([pid_t]()) }
    private let signals = Signals()

    private func cache(_ processes: [pid_t: String], delivered: Bool = true) -> SystemNameCache {
        SystemNameCache(
            processes: { processes.keys.sorted() }, path: { processes[$0] },
            signal: { [signals] process in
                signals.sent.withLock { $0.append(process) }
                return delivered
            })
    }

    @Test("only Apple's resolver is signalled, never a program with the same name elsewhere")
    func onlyTheResolverIsSignalled() {
        let found = cache([10: "/sbin/launchd", 20: "/usr/sbin/mDNSResponder", 30: "/tmp/mDNSResponder", 40: "/usr/sbin/mDNSResponderHelper"])
        #expect(found.forget())
        #expect(signals.sent.withLock { $0 } == [20])
    }

    @Test("a missing resolver or a refused signal is reported")
    func failureIsReported() {
        #expect(!cache([10: "/sbin/launchd"]).forget())
        #expect(!cache([20: SystemNameCache.resolverPath], delivered: false).forget())
    }

    @Test("the resolver is found among the real processes")
    func theResolverIsFound() {
        let paths = SystemNameCache.runningProcesses().compactMap(SystemNameCache.executablePath)
        #expect(paths.filter { $0 == SystemNameCache.resolverPath }.count == 1)
    }
}
