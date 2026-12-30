import Foundation
import SharedTestSupport
import Synchronization
import Testing

@testable import DaemonHost

/// The kernel's word that a file or a folder above it changed, on real files.
@Suite(.tags(.integration))
struct PathWatchIntegrationTests {
    private let scratch = ScratchFolder("path-watch")
    private final class Changes: Sendable { let count = Mutex(0) }
    private let changes = Changes()

    private func observe(_ url: URL, in folder: URL) throws -> PathWatch {
        let watch = PathWatch(url, below: folder.standardizedFileURL.path) { [changes] in changes.count.withLock { $0 += 1 } }
        return try #require(watch)
    }
    /// Whether a change was told within a few seconds; the count begins again.
    private func isTold() async throws -> Bool {
        for _ in 0..<500 where changes.count.withLock({ $0 }) == 0 { try await Task.sleep(for: .milliseconds(10)) }
        return changes.count.withLock { count in
            defer { count = 0 }
            return count > 0
        }
    }

    @Test("a file that is replaced, and one whose folder goes or comes back, are told, and reading is not")
    func changesAreTold() async throws {
        let folder = try scratch.directory()
        let app = folder.appendingPathComponent("App/Contents")
        let program = app.appendingPathComponent("program")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: program)
        try await Task.sleep(for: .milliseconds(100))

        var watch = try observe(program, in: folder)
        _ = try Data(contentsOf: program)
        _ = try FileManager.default.attributesOfItem(atPath: program.path)
        try await Task.sleep(for: .milliseconds(200))
        #expect(changes.count.withLock { $0 } == 0, "looking is no change")
        try Data("new".utf8).write(to: program, options: .atomic)
        #expect(try await isTold())

        watch = try observe(program, in: folder)
        let aside = folder.appendingPathComponent("Aside")
        try FileManager.default.moveItem(at: folder.appendingPathComponent("App"), to: aside)
        #expect(try await isTold())

        watch = try observe(program, in: folder)
        try FileManager.default.moveItem(at: aside, to: folder.appendingPathComponent("App"))
        #expect(try await isTold(), "the watch reaches up to the folder that is still there")
        withExtendedLifetime(watch) {}
    }
}
