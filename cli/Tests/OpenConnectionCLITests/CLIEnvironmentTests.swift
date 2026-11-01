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
}
