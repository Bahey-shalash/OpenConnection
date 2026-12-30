import Foundation
import PolicyCore
import PolicyService
import PortsTestSupport
import SharedTestSupport
import Synchronization
import Testing

@testable import DaemonHost

/// When a service counts as stuck, and that nothing is scheduled while it is not asked anything.
struct HangWatchTests {
    /// A timer a test fires by hand.
    private final class ManualTimer: HangTimer {
        private struct State {
            var handler: (@Sendable () -> Void)?
            var delay: TimeInterval?
        }
        private let state = Mutex(State())
        var delay: TimeInterval? { state.withLock { $0.delay } }
        func setHandler(_ handler: @escaping @Sendable () -> Void) { state.withLock { $0.handler = handler } }
        func fire(in seconds: TimeInterval) { state.withLock { $0.delay = seconds } }
        func cancel() { state.withLock { $0.delay = nil } }
        func ring() {
            let handler = state.withLock { state in
                state.delay = nil
                return state.handler
            }
            handler?()
        }
    }
    private let timer = ManualTimer()
    private let uptime = LockedBox<TimeInterval>(1_000)
    private let questions = LockedBox<[@Sendable () -> Void]>([])
    private let hangs = LockedBox(0)
    private let watch: HangWatch

    init() {
        watch = HangWatch(
            timer: timer, uptime: { [uptime] in uptime.value }, ask: { [questions] in questions.value.append($0) }, onHang: { [hangs] in hangs.value += 1 })
    }
    /// The next look, `late` seconds after it was due.
    private func look(late: TimeInterval = 0) throws {
        uptime.value += try #require(timer.delay, "a look is due") + late
        timer.ring()
    }

    @Test("a question that is answered leaves no timer behind, and without a request there is none")
    func anAnswerLeavesNoTimer() {
        #expect(timer.delay == nil && questions.value.isEmpty)
        watch.requestCame()
        #expect(timer.delay == HangWatch.gap && questions.value.count == 1)
        questions.value[0]()
        #expect(timer.delay == nil)
        #expect(hangs.value == 0)
    }

    @Test("fifteen seconds without an answer are a hang, reported once")
    func noAnswerIsAHang() throws {
        watch.requestCame()
        for _ in 1..<HangWatch.looks { try look() }
        #expect(hangs.value == 0)
        try look()
        #expect(hangs.value == 1)
        #expect(timer.delay == nil)
        #expect(uptime.value == 1_015)
    }

    @Test("an answer that comes late, but comes, is no hang")
    func aLateAnswerIsNoHang() throws {
        watch.requestCame()
        for _ in 1..<HangWatch.looks { try look() }
        questions.value[0]()
        #expect(timer.delay == nil && hangs.value == 0)
    }

    /// A Mac that swaps or is out of processor time holds up the watch as well. Ending the service then would only add to the load.
    @Test("a look that comes too late starts the count again")
    func aLateLookStartsTheCountAgain() throws {
        watch.requestCame()
        for _ in 0..<20 {
            for _ in 1..<HangWatch.looks { try look() }
            try look(late: 2)
        }
        #expect(hangs.value == 0)
        for _ in 0..<HangWatch.looks { try look(late: 0.5) }
        #expect(hangs.value == 1)
    }

    @Test("a busy filter costs one question every five seconds, and an open one is not asked again")
    func aBusyFilterCostsLittle() {
        for _ in 0..<100 { watch.requestCame() }
        #expect(questions.value.count == 1)
        questions.value[0]()
        for _ in 0..<100 { watch.requestCame() }
        #expect(questions.value.count == 1)
        uptime.value += HangWatch.rest
        for _ in 0..<100 { watch.requestCame() }
        #expect(questions.value.count == 2)
    }

    @Test("a service that is shutting down is not watched")
    func aStoppedWatchIsQuiet() {
        watch.requestCame()
        watch.stop()
        #expect(timer.delay == nil)
        timer.ring()
        uptime.value += HangWatch.rest
        watch.requestCame()
        #expect(timer.delay == nil && questions.value.count == 1 && hangs.value == 0)
    }

    /// Found in the test VM: the sign of life came although the coordinator was stuck. An optimized build leaves the wait for an actor out before a
    /// function that does nothing, so the answer has to be given on the coordinator, which stops this test when it is not.
    @Test("the sign of life comes from the coordinator itself")
    func theSignOfLifeComesFromTheCoordinator() async throws {
        let coordinator = try PolicyCoordinator(policy: Policy(rules: []), clock: ManualClock())
        let answers = LockedBox(0)
        await coordinator.answer {
            coordinator.preconditionIsolated()
            answers.value += 1
        }
        #expect(answers.value == 1)
    }

    @Test("the real timer can be set, taken back and set again")
    func theRealTimer() async {
        let real = QueueHangTimer()
        await withCheckedContinuation { rang in
            let once = LockedBox<CheckedContinuation<Void, Never>?>(rang)
            real.setHandler {
                once.value?.resume()
                once.value = nil
            }
            real.fire(in: 3600)
            real.cancel()
            real.fire(in: 0.01)
        }
    }
}
