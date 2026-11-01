import Foundation

/// One holder at a time on the main actor: the others suspend until the holder leaves, then look again.
@MainActor final class AsyncTurnstile {
    private(set) var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func waitForTurn() async {
        while busy { await withCheckedContinuation { waiters.append($0) } }
    }
    func enter() { busy = true }
    func leave() {
        busy = false
        let waiting = waiters
        waiters = []
        for waiter in waiting { waiter.resume() }
    }
}
