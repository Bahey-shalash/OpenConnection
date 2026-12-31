import FileSystemPort
import Foundation
import PolicyWire
import PortsTestSupport
import Synchronization
import Testing

@testable import DaemonHost

/// Which starts count as early ends, what they lead to, and that ending on purpose is none.
struct StartGuardTests {
    private let files = InMemoryFileSystem()
    private let clock = ManualClock()
    private let settings = URL(fileURLWithPath: "/data/settings.json")
    private let program = URL(fileURLWithPath: "/app/daemon")
    private var record: URL { StartGuard.file(beside: settings) }

    init() throws {
        try files.createDirectory(URL(fileURLWithPath: "/data"), mode: 0o700)
        try files.createDirectory(URL(fileURLWithPath: "/app"), mode: 0o755)
        try files.replace(program, with: Data("one".utf8), mode: 0o755, durable: false)
    }
    private func start(boot: String = "boot") -> StartGuard {
        let next = StartGuard(settingsFile: settings, program: program, boot: boot, fileSystem: files, clock: clock)
        next.begin()
        return next
    }
    /// So many starts that ended without a word, as after `kill -9`.
    private func crash(_ times: Int) { for _ in 0..<times { _ = start() } }

    @Test("two crashes take the last change back, three leave the lists out, more make the service wait longer and longer")
    func crashesEscalate() {
        let plans = (0..<12).map { _ in start().plan }
        #expect(plans[0] == StartPlan() && plans[1] == StartPlan())
        #expect(plans[2] == StartPlan(serviceFileGoesBack: true, changesGoBack: true))
        #expect(plans[3] == StartPlan(leavesOutLists: true), "what was taken back is not taken back a second time")
        #expect(plans.dropFirst(4).map(\.wait) == [10, 20, 40, 80, 160, 300, 300, 300])
        #expect(plans.dropFirst(4).allSatisfy { $0.leavesOutLists })
        #expect(files.replacements.dropFirst().allSatisfy { $0.mode == 0o600 && !$0.durable })
    }

    @Test("a start that lasts a minute ends the count and leaves no file", .timeLimit(.minutes(1)))
    func aLastingStartEndsTheCount() async {
        crash(3)
        let lasted = Mutex(0)
        let running = start()
        running.runs { lasted.withLock { $0 += 1 } }
        await clock.waitForSleepers(1)
        clock.advance(by: StartGuard.lastingTime - 1)
        #expect(files.exists(record))
        clock.advance(by: 1)
        while lasted.withLock({ $0 }) == 0 { await Task.yield() }
        #expect(!files.exists(record))
        #expect(clock.sleeperCount == 0, "nothing is left to wake the service")
        #expect(start().plan == StartPlan())
    }

    /// `launchctl kickstart -k`, a shutdown, an uninstall and an update all come here.
    @Test("starts that were ended on purpose do not count, and leave the count of the crashes before them")
    func endingOnPurposeDoesNotCount() {
        for _ in 0..<5 { start().takeBack() }
        #expect(!files.exists(record))
        crash(3)
        for _ in 0..<5 { start().takeBack() }
        #expect(start().plan == StartPlan(leavesOutLists: true))
    }

    @Test("a start that was taken back does not count again when its time comes", .timeLimit(.minutes(1)))
    func aStartTakenBackStaysTakenBack() async {
        crash(1)
        let ended = start()
        ended.runs { Issue.record("it ended before") }
        await clock.waitForSleepers(1)
        ended.takeBack()
        try? files.remove(record)
        clock.advance(by: StartGuard.lastingTime)
        await ended.refused()
        #expect(!files.exists(record), "the uninstalled folder gets no new file")
    }

    @Test("a restart of the Mac or an update tries everything afresh")
    func anotherBootOrProgramStartsAfresh() throws {
        crash(5)
        #expect(start(boot: "next boot").plan == StartPlan())
        crash(5)
        try files.replace(program, with: Data("newer".utf8), mode: 0o755, durable: false)
        #expect(start().plan == StartPlan())
    }

    /// Before the first unlock, with a full disk or an unready Keychain, two refusals in four seconds would have dropped the person's last rule.
    @Test("refused starts make the service wait and take only its own settings file back", .timeLimit(.minutes(1)))
    func refusedStartsTakeNoChangesBack() async {
        var plans: [StartPlan] = []
        for _ in 0..<6 {
            let refused = start()
            plans.append(refused.plan)
            await refused.refused()
        }
        #expect(plans.map(\.wait) == [0, 0, 0, 0, 10, 20])
        #expect(plans.map(\.serviceFileGoesBack) == [false, false, true, false, false, false])
        #expect(plans.allSatisfy { !$0.changesGoBack && !$0.leavesOutLists })
    }

    @Test("what was taken back is told by every start until one lasts")
    func whatWasTakenBackIsTold() {
        crash(2)
        let third = start()
        #expect(third.repairs.isEmpty, "nothing was taken back yet")
        third.tookBack(rules: true)
        #expect(third.repairs == StorageRepairs(rules: true, settings: false, emptiedLists: [], afterCrashes: true))
        third.tookBack(settings: true)
        third.takeBack()
        let fourth = start()
        fourth.tookBackServiceFile()
        #expect(start().repairs == StorageRepairs(rules: true, settings: true, emptiedLists: [], afterCrashes: true, serviceFile: true))
    }

    @Test("a refused start waits when it cannot be counted, and is written down once the folder is there", .timeLimit(.minutes(1)))
    func aStartThatCannotBeCountedWaits() async throws {
        try files.remove(URL(fileURLWithPath: "/data"))
        let first = start()
        let ending = Task { await first.refused() }
        await clock.waitForSleepers(1)
        clock.advance(by: StartGuard.uncountedWait)
        await ending.value
        let second = start()
        try files.createDirectory(URL(fileURLWithPath: "/data"), mode: 0o700)
        second.writeIfMissing()
        #expect(files.exists(record))
        await second.refused()
    }

    @Test("the wait comes before the service's file is touched", .timeLimit(.minutes(1)))
    func theWaitComesFirst() async throws {
        crash(4)
        let waiting = start()
        let prepared = Task { try await waiting.prepare(settingsFile: settings) }
        await clock.waitForSleepers(1)
        clock.advance(by: 10)
        try await prepared.value
    }

    @Test("which files a lasting start has read is kept over later starts, a restart and an update", .timeLimit(.minutes(1)))
    func provenFilesAreRemembered() async throws {
        let rules = URL(fileURLWithPath: "/data/configuration.enc")
        #expect(start().isProven(rules), "there is none, so nothing in it changed")
        files.seed(rules, Data("one".utf8))
        #expect(!start().isProven(rules))
        let lasted = Mutex(false)
        let running = start()
        running.willRead(rules)
        running.runs { lasted.withLock { $0 = true } }
        await clock.waitForSleepers(1)
        clock.advance(by: StartGuard.lastingTime)
        while !lasted.withLock({ $0 }) { await Task.yield() }
        let next = start()
        #expect(next.plan == StartPlan() && next.isProven(rules))
        next.takeBack()
        crash(3)
        try files.replace(program, with: Data("newer".utf8), mode: 0o755, durable: false)
        #expect(start(boot: "next boot").isProven(rules))
        files.now = { Date(timeIntervalSince1970: 1_800_000_060) }
        try files.replace(rules, with: Data("two".utf8), mode: 0o600, durable: false)
        #expect(!start(boot: "next boot").isProven(rules))
    }

    /// A rule that has worked for weeks must not go because the service then crashes twice.
    @Test(
        "a change made while the service runs stays when it ran well with it, and only then",
        .timeLimit(.minutes(1)), arguments: [(80.0, true), (30, false)], [true, false])
    func aChangeTheServiceRanWithStays(change: (age: TimeInterval, stays: Bool), wasEnded: Bool) async throws {
        let rules = URL(fileURLWithPath: "/data/configuration.enc")
        let longUsed = URL(fileURLWithPath: "/data/configuration.enc.settings")
        for file in [rules, longUsed] { files.seed(file, Data("one".utf8)) }
        let running = start()
        running.willRead(rules)
        let lasted = Mutex(false)
        running.runs { lasted.withLock { $0 = true } }
        await clock.waitForSleepers(1)
        clock.advance(by: StartGuard.lastingTime)
        while !lasted.withLock({ $0 }) { await Task.yield() }

        let changed = Date(timeIntervalSince1970: 1_800_100_000)
        files.now = { changed }
        try files.replace(rules, with: Data("two".utf8), mode: 0o600, durable: false)
        files.now = { changed + change.age }
        if wasEnded {
            running.takeBack()
            // The Mac was off for a day: that says nothing about the change.
            files.now = { changed + 86_400 }
        }
        // Loading the first file is what crashes, so nothing is said about the second one after that.
        for _ in 0..<2 { start().lookAtAges(of: [rules, longUsed]) }
        let third = start()
        #expect(third.plan.changesGoBack && third.isProven(rules) == change.stays && third.isProven(longUsed) != wasEnded)
    }

    /// The Mac was off after a power cut, which says nothing about a change made right before it.
    @Test("the time a restart took does not count for a change", .timeLimit(.minutes(1)))
    func theTimeOfARestartDoesNotCount() async throws {
        let rules = URL(fileURLWithPath: "/data/configuration.enc")
        files.seed(rules, Data("one".utf8))
        let running = start()
        running.willRead(rules)
        let lasted = Mutex(false)
        running.runs { lasted.withLock { $0 = true } }
        await clock.waitForSleepers(1)
        clock.advance(by: StartGuard.lastingTime)
        while !lasted.withLock({ $0 }) { await Task.yield() }
        let changed = Date(timeIntervalSince1970: 1_800_100_000)
        files.now = { changed }
        try files.replace(rules, with: Data("two".utf8), mode: 0o600, durable: false)
        files.now = { changed + 86_400 }
        for _ in 0..<2 { start(boot: "next boot").lookAtAges(of: [rules]) }
        #expect(!start(boot: "next boot").isProven(rules))
    }

    @Test("a damaged count is no count")
    func aDamagedCountIsNoCount() {
        crash(3)
        files.seed(record, Data("{".utf8))
        #expect(start().plan == StartPlan())
    }
}
