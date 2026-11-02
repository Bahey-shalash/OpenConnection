import Foundation

@testable import OpenConnectionCLI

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
