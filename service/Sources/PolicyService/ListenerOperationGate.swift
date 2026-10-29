import Foundation
import Synchronization

/// Bounds the operations of one connection during shutdown: it admits operations until it closes, then lets a closer wait until
/// every admitted one has ended. The one drain primitive of the service (DIP-SVC-04): the agent endpoint's calls and a provider
/// connection's flow and DNS calls all run through one.
final class ListenerOperationGate: Sendable {
    private struct State {
        var closing = false
        var active = 0
        var waiters: [CheckedContinuation<Void, Never>] = []
    }
    private let state = Mutex(State())

    /// True once `close` or `closeAndWait` was called: no operation is admitted any more.
    var isClosed: Bool { state.withLock { $0.closing } }

    /// Admits one operation, or refuses (false) once the gate is closed. Every admission is paired with one `end`.
    func begin() -> Bool {
        state.withLock { state in
            guard !state.closing else { return false }
            state.active += 1
            return true
        }
    }
    func end() {
        let ready = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.active -= 1
            guard state.active == 0 else { return [] }
            defer { state.waiters.removeAll() }
            return state.waiters
        }
        for continuation in ready { continuation.resume() }
    }
    /// Refuses every later `begin`, without waiting.
    func close() { state.withLock { $0.closing = true } }
    /// Closes the gate and returns once no admitted operation is left. Callable any number of times.
    func closeAndWait() async {
        await withCheckedContinuation { continuation in
            let idle = state.withLock { state -> Bool in
                state.closing = true
                if state.active == 0 { return true }
                state.waiters.append(continuation)
                return false
            }
            if idle { continuation.resume() }
        }
    }
}
