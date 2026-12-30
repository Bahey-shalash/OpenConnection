import Dispatch
import Foundation
import PolicyWire
import Synchronization

/// Ends a service that is stuck, so that launchd starts another one. A dead service is replaced within a second, but one that lives and does not
/// answer makes every new connection wait until the filter gives up on it.
///
/// It costs nothing while the service works: a request from the filter sends a question to the coordinator and sets a timer, and the answer, which
/// comes at once, takes the timer back. Without requests there is no timer. The timer is on a queue of its own, because the threads Swift's tasks
/// share may be what is stuck. A connection that waits for a person does not hold up the coordinator, so it does not count.
///
/// The time is counted in looks: only one that comes when it was due counts, and one that comes late starts the count again. A Mac that sleeps or
/// swaps so much that nothing runs is no hang. (The clock itself stands still while the Mac sleeps.)
final class HangWatch: Sendable {
    /// Asks the coordinator for a sign of life, and calls back when it came.
    typealias Question = @Sendable (_ answered: @escaping @Sendable () -> Void) -> Void

    /// Five looks three seconds apart: 15 s without an answer.
    static let gap: TimeInterval = 3
    static let looks = 5
    /// A look this much later than it was due does not count.
    static let lateness: TimeInterval = 1
    /// Seconds between two questions while requests keep coming.
    static let rest: TimeInterval = 5

    private struct State {
        /// When the next look is due; nil while no question is open.
        var due: TimeInterval?
        var timelyLooks = 0
        var lastQuestion = -TimeInterval.infinity
        var isStopped = false
    }

    private let state = Mutex(State())
    private let timer: any HangTimer
    private let uptime: @Sendable () -> TimeInterval
    private let ask: Question
    private let onHang: @Sendable () -> Void

    init(timer: any HangTimer, uptime: @escaping @Sendable () -> TimeInterval, ask: @escaping Question, onHang: @escaping @Sendable () -> Void) {
        self.timer = timer
        self.uptime = uptime
        self.ask = ask
        self.onHang = onHang
        timer.setHandler { [weak self] in self?.look() }
    }

    /// Someone waits for an answer of the service. Any thread.
    func requestCame() {
        let now = uptime()
        let asks = state.withLock { state in
            guard !state.isStopped, state.due == nil, now - state.lastQuestion >= Self.rest else { return false }
            state.lastQuestion = now
            state.timelyLooks = 0
            set(&state, at: now)
            return true
        }
        if asks { ask { [weak self] in self?.answered() } }
    }

    func stop() {
        state.withLock { state in
            state.isStopped = true
            state.due = nil
            timer.cancel()
        }
    }

    private func answered() {
        state.withLock { state in
            guard state.due != nil else { return }
            state.due = nil
            timer.cancel()
        }
    }

    private func look() {
        let now = uptime()
        let hangs = state.withLock { state in
            guard let due = state.due else { return false }
            state.timelyLooks = now - due > Self.lateness ? 0 : state.timelyLooks + 1
            guard state.timelyLooks < Self.looks else {
                state.due = nil
                return true
            }
            set(&state, at: now)
            return false
        }
        guard hangs else { return }
        Log.error(.policy, "The service did not answer for \(Int(Self.gap) * Self.looks) s. It ends now, and macOS starts it again")
        onHang()
    }

    private func set(_ state: inout State, at now: TimeInterval) {
        state.due = now + Self.gap
        timer.fire(in: Self.gap)
    }
}

/// One timer that is set again and again. Its handler may be running while it is set or cancelled.
protocol HangTimer: Sendable {
    func setHandler(_ handler: @escaping @Sendable () -> Void)
    func fire(in seconds: TimeInterval)
    func cancel()
}

/// The timer on a dispatch queue of its own, which gets a thread whatever the others do. Dispatch's clock stands still while the Mac sleeps.
final class QueueHangTimer: HangTimer {
    private let source: Mutex<any DispatchSourceTimer>

    init() {
        let queue = DispatchQueue(label: "local.openconnection.policy.hang-watch", qos: .userInitiated)
        source = Mutex(DispatchSource.makeTimerSource(queue: queue))
    }
    deinit { source.withLock { $0.cancel() } }

    func setHandler(_ handler: @escaping @Sendable () -> Void) {
        source.withLock {
            $0.setEventHandler(handler: handler)
            $0.schedule(deadline: .distantFuture)
            $0.activate()
        }
    }
    func fire(in seconds: TimeInterval) { source.withLock { $0.schedule(deadline: .now() + seconds, leeway: .milliseconds(200)) } }
    /// Set to never instead of cancelled, so that it can be set again.
    func cancel() { source.withLock { $0.schedule(deadline: .distantFuture) } }
}
