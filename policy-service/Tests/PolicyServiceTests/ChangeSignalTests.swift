import Foundation
import Synchronization
import Testing

@testable import PolicyService

/// `ChangeSignal`: an open call hears of a change, also of one that came before it, and ends with its caller.
@Suite(.timeLimit(.minutes(1))) struct ChangeSignalTests {
    private let signal = ChangeSignal()
    private let caller = UUID()

    @Test("a waiting call hears of the change, and a change that came first is not missed")
    func aChangeEndsTheCall() async {
        let count = signal.count
        async let news = signal.wait(past: count, for: caller) { true }
        while !signal.isFollowed, !Task.isCancelled { await Task.yield() }
        signal.raise()
        #expect(await news)
        #expect(await signal.wait(past: count, for: caller) { true }, "raised since the count was read")
    }

    @Test("a second call of the caller ends the first, and the end of the caller ends its call")
    func aCallerHasOneCall() async {
        let count = signal.count
        let first = Task { await signal.wait(past: count, for: caller) { true } }
        while !signal.isFollowed, !Task.isCancelled { await Task.yield() }
        let second = Task { await signal.wait(past: count, for: caller) { true } }
        #expect(await first.value == false)
        signal.end(caller)
        #expect(await second.value == false)
        #expect(!signal.isFollowed)
        #expect(await signal.wait(past: count, for: caller) { false } == false, "a closed caller does not wait")
        #expect(!signal.isFollowed)
    }
}
