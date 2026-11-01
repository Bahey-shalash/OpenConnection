import Foundation
import Testing

/// Something a test waits for that happens on another thread: a callback, a push, a request reaching a server. It replaces
/// `XCTestExpectation`: the callback calls `fulfill()`, the test calls `await wait()`.
///
/// Assert in the test body after `wait()`, on values the callback stored. A `#expect` inside a callback that runs on an XPC or
/// dispatch thread is not tied to the test that started it.
///
/// The timeout is real time and only ends a wait that a regression made endless: it records an issue and returns.
public final class Occurrence: @unchecked Sendable {
    private let lock = NSLock()
    private let times: Int
    private var count = 0
    private var waiter: CheckedContinuation<Bool, Never>?

    public init(times: Int = 1) { self.times = times }

    /// Records one occurrence.
    public func fulfill() {
        let resumed = lock.withLock { () -> CheckedContinuation<Bool, Never>? in
            count += 1
            guard count >= times, let waiter else { return nil }
            self.waiter = nil
            return waiter
        }
        resumed?.resume(returning: true)
    }

    /// Returns once `fulfill()` has been called `times` times, or records an issue at the caller after `timeout`.
    public func wait(
        timeout: Duration = .seconds(10), _ comment: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        let timer = Task {
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            self.expire()
        }
        let happened = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let ready = lock.withLock { () -> Bool in
                if count >= times { return true }
                waiter = continuation
                return false
            }
            if ready { continuation.resume(returning: true) }
        }
        timer.cancel()
        if !happened {
            let seen = lock.withLock { count }
            let detail: String = comment.map { ": \($0)" } ?? ""
            Issue.record("timed out after \(timeout) with \(seen) of \(times) occurrences\(detail)", sourceLocation: sourceLocation)
        }
    }

    private func expire() {
        let resumed = lock.withLock { () -> CheckedContinuation<Bool, Never>? in
            defer { waiter = nil }
            return waiter
        }
        resumed?.resume(returning: false)
    }
}
