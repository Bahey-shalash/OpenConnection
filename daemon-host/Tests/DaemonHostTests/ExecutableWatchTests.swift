import FileSystemPort
import Foundation
import PortsTestSupport
import Synchronization
import Testing

@testable import DaemonHost

/// The service notices that an update replaced its program, on a `ManualClock` and an in-memory file system.
struct ExecutableWatchTests {
    private let program = URL(fileURLWithPath: "/app/daemon")
    private let clock = ManualClock()
    private let files: InMemoryFileSystem
    private let watch: ExecutableWatch
    private final class Calls: Sendable { let count = Mutex(0) }
    private let calls = Calls()

    init() throws {
        files = InMemoryFileSystem(now: { [clock] in clock.now() })
        try files.createDirectory(URL(fileURLWithPath: "/app"), mode: 0o755)
        try files.replace(program, with: Data("old".utf8), mode: 0o755, durable: false)
        watch = ExecutableWatch(executable: program, fileSystem: files, clock: clock)
        watch.start { [calls] in calls.count.withLock { $0 += 1 } }
    }
    private var replacements: Int { calls.count.withLock { $0 } }
    /// One look; the watch sleeps again afterwards unless it has reported.
    private func look() async {
        await clock.waitForSleepers(1)
        clock.advance(by: ExecutableWatch.interval)
    }

    /// Found in the test VM: an updated app went on running the old service.
    @Test("a new program is reported once two looks find the same file, and only then", .timeLimit(.minutes(1)))
    func aNewProgramIsReportedOnceItIsComplete() async throws {
        await look()
        await clock.waitForSleepers(1)
        try files.replace(program, with: Data("half".utf8), mode: 0o755, durable: false)
        await look()
        await clock.waitForSleepers(1)
        try files.replace(program, with: Data("complete".utf8), mode: 0o755, durable: false)
        await look()
        await clock.waitForSleepers(1)
        #expect(replacements == 0, "the file changed between the looks, so it may still be copied")
        await look()
        while replacements == 0 { await Task.yield() }
        await watch.stop()
        #expect(replacements == 1)
    }

    @Test("a missing program, as while the app is moved, is not a replacement", .timeLimit(.minutes(1)))
    func aMissingProgramIsNotAReplacement() async throws {
        await clock.waitForSleepers(1)
        try files.remove(program)
        for _ in 0..<3 { await look() }
        await clock.waitForSleepers(1)
        #expect(replacements == 0)
        await watch.stop()
        #expect(clock.sleeperCount == 0)
    }
}
