import Foundation

@testable import OpenConnectionCLI

/// Files kept in memory so tests never touch the disk.
final class MemoryFiles: @unchecked Sendable {
    private let lock = NSLock()
    private var files: [String: Data] = [:]
    var stdin = Data()
    subscript(path: String) -> Data? {
        get { lock.withLock { files[path] } }
        set { lock.withLock { files[path] = newValue } }
    }
    func write(_ path: String, _ data: Data, replace: Bool) throws {
        try lock.withLock {
            if !replace, files[path] != nil { throw CLIError.failure("\(path) exists; use --force to replace it") }
            files[path] = data
        }
    }
}
