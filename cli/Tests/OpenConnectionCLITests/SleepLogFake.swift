import Foundation

/// The waits of a command that polls, noted instead of slept.
final class SleepLog: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [Double] = []
    /// Called with the number of sleeps so far, before sleep returns; lets a test change the fake between polls.
    var onSleep: (@Sendable (Int) -> Void)?
    var intervals: [Double] { lock.withLock { list } }
    func sleep(_ s: Double) async throws {
        let n = lock.withLock {
            list.append(s)
            return list.count
        }
        onSleep?(n)
    }
}
