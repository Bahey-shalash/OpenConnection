import Foundation

@testable import OpenConnectionCLI

/// A stream that takes nothing, as a full disk does.
struct FailedSink: TextSink {
    var failure: String? { "No space left on device" }
    func write(_ text: String) {}
}

/// Collects output.
final class BufferSink: TextSink, @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = ""
    init() {}
    func write(_ text: String) {
        lock.lock()
        buffer += text
        lock.unlock()
    }
    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return buffer
    }
}
