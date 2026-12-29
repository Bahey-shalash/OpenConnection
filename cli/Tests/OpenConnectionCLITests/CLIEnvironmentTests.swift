import Foundation
import PortsTestSupport
import SharedTestSupport
import Testing

@testable import OpenConnectionCLI

/// The live environment's file writer, in a scratch folder.
struct CLIEnvironmentTests {
    private let scratch = ScratchFolder("cli-environment")

    /// Pins invariants.md M30: the file `--backup-current` writes is owner-only (0600) and an existing file is never replaced without
    /// `--force`. Uses the live environment's writer, which the command calls.
    @Test("a written file is owner-only and never replaced without force")
    func backupCurrentIsWrittenOwnerOnlyAndNeverReplacedWithoutForce() throws {
        let folder = try scratch.directory()
        let path = folder.appendingPathComponent("before.json").path
        let env = CLIEnvironment.live(clock: ManualClock())
        try env.writeFile(path, Data("{}\n".utf8), false)
        let mode = try #require(FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber)
        #expect(mode.uint16Value == 0o600)
        let error = #expect(throws: CLIError.self) { try env.writeFile(path, Data("[]".utf8), false) }
        #expect(error?.message.contains("exists; use --force") == true, "\(String(describing: error))")
        #expect(try Data(contentsOf: URL(fileURLWithPath: path)) == Data("{}\n".utf8))
        try env.writeFile(path, Data("[]".utf8), true)
        #expect(try Data(contentsOf: URL(fileURLWithPath: path)) == Data("[]".utf8))
    }

    /// The new file is written beside the old one and takes its name when it is complete, so a write that fails leaves the old backup whole.
    @Test("force replaces the file in one step and writes through a link")
    func forceReplacesTheFileInOneStep() throws {
        let folder = try scratch.directory()
        let file = folder.appendingPathComponent("backup.json")
        let link = folder.appendingPathComponent("link.json")
        try Data("old".utf8).write(to: file)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        let reader = try FileHandle(forReadingFrom: file)
        defer { try? reader.close() }
        try CLIEnvironment.live(clock: ManualClock()).writeFile(link.path, Data("new".utf8), true)
        #expect(try Data(contentsOf: file) == Data("new".utf8))
        #expect(try reader.readToEnd() == Data("old".utf8), "the old file was replaced, not emptied")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["backup.json", "link.json"], "no temporary file is left")
    }

    @Test("a file is read whole up to the limit, and one that never ends is refused")
    func aFileThatNeverEndsIsRefused() throws {
        let file = try scratch.directory().appendingPathComponent("ten")
        try Data(repeating: 7, count: 10).write(to: file)
        #expect(try CLIEnvironment.readBounded(file.path, limit: 10) == Data(repeating: 7, count: 10))
        #expect(throws: CLIError.self) { try CLIEnvironment.readBounded(file.path, limit: 9) }
        #expect(throws: CLIError.self) { try CLIEnvironment.readBounded("/dev/zero", limit: 4096) }
        #expect(throws: (any Error).self) { try CLIEnvironment.readBounded(file.path + "-missing") }
    }
}
