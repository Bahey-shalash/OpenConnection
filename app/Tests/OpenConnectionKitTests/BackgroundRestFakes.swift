import Foundation
@testable import OpenConnectionKit

/// A process with the memory, the person and the other processes a test gives it. Nothing is started and nothing quits.
@MainActor final class FakeAppProcess: AppProcess {
    @MainActor final class Successor: AppSuccessor {
        private(set) var isDismissed = false
        func dismiss() { isDismissed = true }
    }
    struct NoRoom: Error {}

    let identifier: Int32
    var footprint: UInt64 = 24 << 20
    var secondsSinceInput: TimeInterval = 600
    var showsDialog = false
    /// Processes that run beside this one.
    var running: Set<Int32> = []
    var refusesToStart = false
    /// Runs while macOS starts the successor.
    var whileStarting: () -> Void = {}
    private(set) var letGo = 0
    private(set) var hasQuit = false
    private(set) var starts: [(arguments: [String], environment: [String: String])] = []
    let successor = Successor()

    init(identifier: Int32 = 100) { self.identifier = identifier }
    func letGoOfMemory() { letGo += 1 }
    func isRunning(_ process: Int32) -> Bool { running.contains(process) }
    func startSuccessor(arguments: [String], environment: [String: String]) async throws -> any AppSuccessor {
        starts.append((arguments, environment))
        whileStarting()
        if refusesToStart { throw NoRoom() }
        return successor
    }
    func quit() { hasQuit = true }
}
