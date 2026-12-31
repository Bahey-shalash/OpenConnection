import Foundation
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// What happens after the last window closed: the pages' data goes, and a fresh copy of the app takes over when that is worth it.
@MainActor struct BackgroundRestTests {
    private let clock = ManualClock()
    private let files = InMemoryFileSystem()
    private let process = FakeAppProcess()
    private var noteURL: URL { URL(fileURLWithPath: "/oc-test/renewal.json") }

    private func makeRest(predecessor: Int32? = nil, environment: [String: String] = [:], compiledIn: Bool = true) -> BackgroundRest {
        BackgroundRest(
            process: process, notes: RenewalNoteFile(url: noteURL, fileSystem: files), clock: clock, predecessor: predecessor,
            switches: DevelopmentSwitches(environment, compiledIn: compiledIn))
    }
    /// Lets the next wait of the wind-down pass.
    private func pass(_ seconds: TimeInterval) async {
        await clock.waitForSleepers()
        clock.advance(by: seconds)
    }
    /// Closes the last window and waits until a renewal is being considered.
    private func closeAndWait(_ rest: BackgroundRest) async {
        rest.windowsChanged(open: false)
        await pass(BackgroundRest.release)
        await until("the pages' data went") { rest.isResting }
        await pass(BackgroundRest.renewal - BackgroundRest.release)
    }
    /// The wind-down ended without starting anything.
    private func expectNothingStarted(_ why: Comment) async {
        for _ in 0..<50 { await Task.yield() }
        #expect(process.starts.isEmpty, why)
        #expect(!process.hasQuit, why)
    }

    @Test("seconds after the last window closed the pages' data goes, and it is back before a window opens")
    func secondsAfterTheClosingThePagesDataGoes() async {
        let rest = makeRest()
        var rested = 0
        rest.onRest = { rested += 1 }
        rest.windowsChanged(open: false)
        await clock.waitForSleepers()
        clock.advance(by: BackgroundRest.release - 1)
        #expect(!rest.isResting, "a window opened again at once finds everything in place")
        clock.advance(by: 1)
        await until("the app rests") { process.letGo == 1 }
        #expect(rest.isResting)
        #expect(rested == 1)
        rest.wake()
        #expect(!rest.isResting)
    }

    @Test("a window that opens again in time stops all of it")
    func aWindowThatOpensAgainStopsAllOfIt() async {
        process.footprint = 115 << 20
        let rest = makeRest()
        var opened = 0
        rest.onWindow = { opened += 1 }
        rest.windowsChanged(open: false)
        await clock.waitForSleepers()
        rest.windowsChanged(open: true)
        await until("the wait was called off") { clock.sleeperCount == 0 }
        clock.advance(by: 3600)
        await expectNothingStarted("the window is open")
        #expect(!rest.isResting)
        #expect(opened == 1)
    }

    @Test("a distribution build renews itself too, and hands the new copy no variables")
    func aDistributionBuildRenewsItself() async throws {
        process.footprint = 115 << 20
        let rest = makeRest(environment: ["OPENCONNECTION_STATE_DIR": "/state", "OPENCONNECTION_RENEW_AFTER": "20"], compiledIn: false)
        #expect(rest.renewsAfter == BackgroundRest.renewal, "the switch that shortens the wait is not seen")
        await closeAndWait(rest)
        await until("this copy left") { process.hasQuit }
        #expect(process.starts.map(\.arguments) == [["--take-over-from", "100"]])
        #expect(process.starts.first?.environment == [:])
        #expect(try RenewalNoteFile(url: noteURL, fileSystem: files).take(from: 100) != nil)
    }

    @Test("a fresh copy takes over once the memory did not come back, and gets a note")
    func aFreshCopyTakesOver() async throws {
        process.footprint = 115 << 20
        let rest = makeRest(environment: ["OPENCONNECTION_STATE_DIR": "/state"])
        rest.handOver = { $0.reportedLists = ["list"] }
        await closeAndWait(rest)
        await until("this copy left") { process.hasQuit }
        #expect(process.starts.map(\.arguments) == [["--take-over-from", "100"]])
        #expect(process.starts.first?.environment == ["OPENCONNECTION_STATE_DIR": "/state"])
        let note = try #require(RenewalNoteFile(url: noteURL, fileSystem: files).take(from: 100))
        #expect(note.footprint == 115 << 20)
        #expect(note.reportedLists == ["list"])
        #expect(!process.successor.isDismissed)
    }

    @Test("memory that came back by itself needs no fresh copy, and nothing keeps ticking")
    func memoryThatCameBackNeedsNoFreshCopy() async {
        process.footprint = 30 << 20
        await closeAndWait(makeRest())
        await expectNothingStarted("the footprint is that of a fresh start")
        #expect(clock.sleeperCount == 0)
    }

    @Test("it waits for a quiet moment: nobody at the Mac, no dialog and nothing under way")
    func itWaitsForAQuietMoment() async {
        process.footprint = 115 << 20
        process.secondsSinceInput = 0.2
        let rest = makeRest()
        var isBusy = true
        rest.isBusy = { isBusy }
        await closeAndWait(rest)
        await expectNothingStarted("somebody is typing")
        process.secondsSinceInput = 600
        await pass(BackgroundRest.retry)
        await expectNothingStarted("a question waits")
        isBusy = false
        process.showsDialog = true
        await pass(BackgroundRest.retry)
        await expectNothingStarted("a dialog is open")
        process.showsDialog = false
        await pass(BackgroundRest.retry)
        await until("the quiet moment was used") { process.hasQuit }
    }

    @Test("a question that comes while the new copy starts keeps the old one, which has it on screen")
    func aQuestionDuringTheStartKeepsTheOldCopy() async {
        process.footprint = 115 << 20
        let rest = makeRest()
        var isBusy = false
        rest.isBusy = { isBusy }
        process.whileStarting = { isBusy = true }
        await closeAndWait(rest)
        await until("the new copy is sent away") { process.successor.isDismissed }
        #expect(!process.hasQuit)
        #expect(!files.exists(noteURL))
        isBusy = false
        clock.advance(by: 3600)
        for _ in 0..<50 { await Task.yield() }
        #expect(process.starts.count == 1, "one try for each closing")
    }

    @Test("a window that opens while the new copy starts keeps the old one")
    func aWindowDuringTheStartKeepsTheOldCopy() async {
        process.footprint = 115 << 20
        let rest = makeRest()
        process.whileStarting = { rest.windowsChanged(open: true) }
        await closeAndWait(rest)
        await until("the new copy is sent away") { process.successor.isDismissed }
        #expect(!process.hasQuit)
        #expect(!rest.isResting)
    }

    @Test("when macOS does not start the new copy, the old one goes on and leaves no note")
    func aFailedStartChangesNothing() async {
        process.footprint = 115 << 20
        process.refusesToStart = true
        await closeAndWait(makeRest())
        await until("the start was tried") { process.starts.count == 1 }
        await until("the note is gone") { !files.exists(noteURL) }
        #expect(!process.hasQuit)
        #expect(clock.sleeperCount == 0)
    }

    @Test("a start without a window is no closing: it measures itself and never renews")
    func aStartWithoutAWindowIsNoClosing() async {
        process.footprint = 300 << 20
        let rest = makeRest()
        rest.startedWithoutWindow()
        rest.windowsChanged(open: false)
        await pass(BackgroundRest.settled)
        await until("it was measured") { rest.policy.fresh == 300 << 20 }
        clock.advance(by: 86_400)
        await expectNothingStarted("no window has been open")
        #expect(clock.sleeperCount == 0)
    }

    @Test("a copy whose own start is as large as what it replaced never starts another")
    func aRenewalThatDidNotHelpIsNotRepeated() async throws {
        process.footprint = 300 << 20
        let notes = RenewalNoteFile(url: noteURL, fileSystem: files)
        try notes.write(RenewalNote(process: 7, footprint: 305 << 20))
        let rest = makeRest(predecessor: 7)
        rest.startedWithoutWindow()
        _ = await rest.takeOver()
        await pass(BackgroundRest.settled)
        await until("it was measured") { rest.policy.fresh != nil }
        rest.windowsChanged(open: true)
        process.footprint = 500 << 20
        await closeAndWait(rest)
        await expectNothingStarted("the last renewal brought nothing")
    }

    @Test("the new copy waits until the old one has left before it is in charge")
    func theNewCopyWaitsForTheOldOne() async throws {
        process.running = [7]
        let note = RenewalNote(process: 7, footprint: 115 << 20)
        try RenewalNoteFile(url: noteURL, fileSystem: files).write(note)
        let rest = makeRest(predecessor: 7)
        #expect(!rest.isInCharge, "no second menu bar item")
        let taking = Task { await rest.takeOver() }
        await clock.waitForSleepers()
        #expect(!rest.isInCharge)
        process.running = []
        clock.advance(by: 0.1)
        #expect(await taking.value == .work(note))
        #expect(rest.isInCharge)
        #expect(rest.policy.before == 115 << 20)
    }

    @Test("the new copy quits when the old one stays")
    func theNewCopyQuitsWhenTheOldOneStays() async {
        process.running = [7]
        let rest = makeRest(predecessor: 7)
        let taking = Task { await rest.takeOver() }
        await clock.waitForSleepers()
        clock.advance(by: BackgroundRest.patience)
        #expect(await taking.value == .leave)
        #expect(process.hasQuit)
        #expect(!rest.isInCharge)
    }

    /// 130 MB for a menu bar item, seen by the owner on 31 December 2026: the change came five minutes later, and only once the Mac was left alone.
    @Test("the memory is back within ten seconds, also for someone who goes on working")
    func theMemoryIsBackWithinSeconds() async {
        process.footprint = 130 << 20
        process.secondsSinceInput = 1.5
        let rest = makeRest()
        let closed = clock.uptime()
        await closeAndWait(rest)
        await until("the new copy took over") { process.hasQuit }
        #expect(clock.uptime() - closed <= 10)
    }

    @Test("the panel's memory comes back too, a little later")
    func thePanelsMemoryComesBack() async {
        let rest = makeRest()
        rest.startedWithoutWindow()
        await pass(BackgroundRest.settled)
        await until("it was measured") { rest.policy.fresh != nil }
        process.footprint = 60 << 20
        rest.smallWindowClosed()
        rest.smallWindowClosed()
        await pass(BackgroundRest.release)
        await until("the pages' data went") { rest.isResting }
        await pass(BackgroundRest.renewal)
        await expectNothingStarted("the person may click again")
        clock.advance(by: BackgroundRest.renewalAfterPanel)
        await until("the new copy took over") { process.hasQuit }
        #expect(process.starts.count == 1)
    }

    @Test("after the panel the menu bar item goes only when nobody has touched the Mac for a minute")
    func afterThePanelNobodyIsThere() async {
        let rest = makeRest()
        rest.startedWithoutWindow()
        await pass(BackgroundRest.settled)
        await until("it was measured") { rest.policy.fresh != nil }
        process.footprint = 60 << 20
        process.secondsSinceInput = 20
        rest.smallWindowClosed()
        await pass(BackgroundRest.release)
        await pass(BackgroundRest.renewalAfterPanel - BackgroundRest.release)
        await expectNothingStarted("the person is at the Mac")
        let letGo = process.letGo
        rest.smallWindowClosed()
        await clock.waitForNextWake(in: BackgroundRest.release)
        await pass(BackgroundRest.release)
        await until("a panel used meanwhile was tidied up after as well") { process.letGo > letGo }
        await pass(BackgroundRest.renewalAfterPanel - BackgroundRest.release)
        await clock.waitForNextWake(in: BackgroundRest.quietAfterPanel - 20)
        process.secondsSinceInput = BackgroundRest.quietAfterPanel
        clock.advance(by: BackgroundRest.quietAfterPanel - 20)
        await until("the new copy took over") { process.hasQuit }
    }

    @Test("a small window that closes beside an open one changes nothing, nor does one that closes with the last")
    func aSmallWindowBesideAnOpenOneChangesNothing() async {
        process.footprint = 115 << 20
        let rest = makeRest()
        rest.smallWindowClosed()
        clock.advance(by: 3600)
        await expectNothingStarted("a window is open")
        rest.windowsChanged(open: false)
        rest.smallWindowClosed()
        await pass(BackgroundRest.release)
        await until("the pages' data went") { rest.isResting }
        await pass(BackgroundRest.renewal - BackgroundRest.release)
        await until("no longer wait than after the window") { process.hasQuit }
    }

    @Test("a check in a test machine can shorten the wait")
    func aCheckCanShortenTheWait() async {
        process.footprint = 115 << 20
        let rest = makeRest(environment: ["OPENCONNECTION_RENEW_AFTER": "20"])
        rest.windowsChanged(open: false)
        await pass(BackgroundRest.release)
        await pass(20 - BackgroundRest.release)
        await until("the new copy took over") { process.hasQuit }
    }
}
