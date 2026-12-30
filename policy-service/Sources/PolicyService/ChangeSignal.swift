import Foundation
import Synchronization

/// Calls that stay open until something may have changed. Whoever waits reads `count` before looking at the thing itself, so a change in
/// between is not missed. Never blocks, and may be raised from any thread.
final class ChangeSignal: Sendable {
    private struct State {
        var count: UInt64 = 0
        var calls: [UUID: CheckedContinuation<Bool, Never>] = [:]
        /// Everybody who waited and has not ended, also between two calls.
        var followers = Set<UUID>()
    }
    private let state = Mutex(State())

    var count: UInt64 { state.withLock { $0.count } }
    var isFollowed: Bool { state.withLock { !$0.followers.isEmpty } }

    func raise() {
        let calls = state.withLock { state in
            state.count += 1
            defer { state.calls = [:] }
            return state.calls.values
        }
        for call in calls { call.resume(returning: true) }
    }
    /// Returns true once the signal was raised more often than `count`. A caller has one call; an earlier one returns false, and so does this
    /// one when `end` is called or `isOpen` says no.
    func wait(past count: UInt64, for caller: UUID, isOpen: @Sendable () -> Bool) async -> Bool {
        await withCheckedContinuation { call in
            let (earlier, answer) = state.withLock { state -> (CheckedContinuation<Bool, Never>?, Bool?) in
                guard state.count == count else { return (nil, true) }
                guard isOpen() else { return (nil, false) }
                state.followers.insert(caller)
                return (state.calls.updateValue(call, forKey: caller), nil)
            }
            earlier?.resume(returning: false)
            if let answer { call.resume(returning: answer) }
        }
    }
    /// Ends the caller's call. A caller that is closed first (`isOpen`) cannot wait again.
    func end(_ caller: UUID) {
        let call = state.withLock { state in
            state.followers.remove(caller)
            return state.calls.removeValue(forKey: caller)
        }
        call?.resume(returning: false)
    }
}
