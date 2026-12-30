import FileSystemPort
import Foundation
import PortsTestSupport
import Synchronization
import Testing

@testable import DaemonHost

/// The service notices that an update replaced its program, on a `ManualClock` and an in-memory file system. Nothing tells of a change unless a
/// test does (`changed`).
struct ExecutableWatchTests {
    private let program = URL(fileURLWithPath: "/app/daemon")
    private let clock = ManualClock()
    private let files: InMemoryFileSystem
    private let watch: ExecutableWatch
    private final class Calls: Sendable {
        let count = Mutex(0)
        let onChange = Mutex<(@Sendable () -> Void)?>(nil)
    }
    private let calls = Calls()

    init() throws {
        files = InMemoryFileSystem(now: { [clock] in clock.now() })
        try files.createDirectory(URL(fileURLWithPath: "/app"), mode: 0o755)
        try files.replace(program, with: Data("old".utf8), mode: 0o755, durable: false)
        watch = ExecutableWatch(executable: program, fileSystem: files, clock: clock) { _, _ in nil }
        watch.start { [calls] in calls.count.withLock { $0 += 1 } }
    }
    /// A watch that is told of changes, in place of the one that looks.
    private func toldWatch() async -> ExecutableWatch {
        await watch.stop()
        let told = ExecutableWatch(executable: program, fileSystem: files, clock: clock) { [calls] _, onChange in
            calls.onChange.withLock { $0 = onChange }
            return true
        }
        told.start { [calls] in calls.count.withLock { $0 += 1 } }
        await sleeping()
        return told
    }
    private func changed() { calls.onChange.withLock { $0 }?() }
    /// Returns once the loop sleeps until its next look half a minute away.
    private func rested() async { await clock.waitForNextWake(in: ExecutableWatch.interval) }
    /// The loop rests: one sleeper for the wall clock, one for uptime.
    private func sleeping() async { await clock.waitForSleepers(2) }
    private var replacements: Int { calls.count.withLock { $0 } }
    /// One look; the watch sleeps again afterwards unless it has reported.
    private func look() async {
        await rested()
        clock.advance(by: ExecutableWatch.interval)
    }

    /// Found in the test VM: an updated app went on running the old service.
    @Test("a new program is reported once two looks find the same file, and only then", .timeLimit(.minutes(1)))
    func aNewProgramIsReportedOnceItIsComplete() async throws {
        await look()
        await rested()
        try files.replace(program, with: Data("half".utf8), mode: 0o755, durable: false)
        await look()
        await rested()
        try files.replace(program, with: Data("complete".utf8), mode: 0o755, durable: false)
        await look()
        await rested()
        #expect(replacements == 0, "the file changed between the looks, so it may still be copied")
        await look()
        while replacements == 0, !Task.isCancelled { await Task.yield() }
        await watch.stop()
        #expect(replacements == 1)
    }

    @Test("a missing program, as while the app is moved, is not a replacement", .timeLimit(.minutes(1)))
    func aMissingProgramIsNotAReplacement() async throws {
        await rested()
        try files.remove(program)
        for _ in 0..<3 { await look() }
        await rested()
        #expect(replacements == 0)
        await watch.stop()
        #expect(clock.sleeperCount == 0)
    }

    @Test("a watch that is told of changes looks once in five minutes", .timeLimit(.minutes(1)))
    func aToldWatchRests() async {
        let watch = await toldWatch()
        #expect(await clock.passQuietly(3_600) == 12)
        await watch.stop()
    }

    @Test("a change is looked at within a second, and the new program counts half a minute later", .timeLimit(.minutes(1)))
    func aToldChange() async throws {
        let watch = await toldWatch()
        try files.replace(program, with: Data("newer".utf8), mode: 0o755, durable: false)
        changed()
        await clock.waitForNextWake(in: ExecutableWatch.pause)
        clock.advance(by: ExecutableWatch.pause)
        await rested()
        clock.advance(by: ExecutableWatch.interval)
        while replacements == 0, !Task.isCancelled { await Task.yield() }
        await watch.stop()
    }

    @Test("a change nobody told of is found by the next look", .timeLimit(.minutes(1)))
    func anUntoldChange() async throws {
        let watch = await toldWatch()
        try files.replace(program, with: Data("newer".utf8), mode: 0o755, durable: false)
        clock.advance(by: ExecutableWatch.longestRest)
        await rested()
        clock.advance(by: ExecutableWatch.interval)
        while replacements == 0, !Task.isCancelled { await Task.yield() }
        await watch.stop()
    }
}
