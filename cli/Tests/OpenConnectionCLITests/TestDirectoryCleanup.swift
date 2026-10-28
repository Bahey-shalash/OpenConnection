import Foundation

/// Folders the tests create under /private/tmp. Removed when the test process exits, because some tests keep a folder
/// across a simulated restart and so can't delete it themselves.
enum TestDirectoryCleanup {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var folders: [URL] = []
    nonisolated(unsafe) private static var registered = false

    static func track(_ url: URL) {
        lock.lock()
        defer { lock.unlock() }
        folders.append(url)
        if !registered {
            registered = true
            atexit { TestDirectoryCleanup.removeAll() }
        }
    }

    private static func removeAll() {
        lock.lock()
        let all = folders
        folders.removeAll()
        lock.unlock()
        for url in all { try? FileManager.default.removeItem(at: url) }
    }
}
