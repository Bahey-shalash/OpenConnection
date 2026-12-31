import Foundation
import Testing

@testable import OpenConnectionUpdater

/// Going back to the kept version (BUG-UPD-02): it is installed only after the same identity and signature admission as an update.
extension UpdateControllerTests {
    private var backupDir: URL { root.appendingPathComponent("backup") }
    private func backups() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: backupDir.path)) ?? []).filter { !$0.hasPrefix(".") } }

    /// Installs 2.0 over 1.0 with a passing verifier, so the backup folder holds 1.0.
    private func installUpdate() async throws {
        let item = Fixture.item()
        serveDownload(item)
        let c = try controller(verifier: FakeVerifier())
        _ = try c.install(try await c.stage(item))
        #expect(Fixture.marker(running) == "new")
    }

    @Test("going back installs the kept version and keeps the bad one")
    func rollbackToPrevious() async throws {
        let item = Fixture.item()
        serveDownload(item)
        let c = try controller()
        _ = try c.install(try await c.stage(item))
        #expect(c.previousVersion() != nil, "the version that comes back can be named first")
        let r = try c.rollbackToPrevious()
        #expect(Fixture.marker(running) == "old")
        #expect(r.installed.build == 10)
        #expect(Fixture.marker(r.backup) == "new")  // the bad version is now the kept one
    }

    @Test("going back without a backup fails")
    func rollbackWithoutBackupFails() throws {
        let c = try controller()
        #expect(throws: UpdateError.noPreviousVersion) { try c.rollbackToPrevious() }
    }

    @Test("a rollback is refused when the backup's signature fails and the installed app is untouched")
    func rollbackRefusedWhenBackupSignatureFailsAndInstalledAppUntouched() async throws {
        try await installUpdate()
        let c = try controller(verifier: FakeVerifier(error: .codeSignatureInvalid("a sealed resource is missing")))
        #expect(throws: UpdateError.codeSignatureInvalid("a sealed resource is missing")) { try c.rollbackToPrevious() }
        #expect(Fixture.marker(running) == "new")
        #expect(try BundleInfo.read(from: running).build == 20)
        #expect(try FileManager.default.contentsOfDirectory(atPath: installDir.path) == ["OpenConnection.app"])
        #expect(backups() == ["OpenConnection-1.0-10.app"], "the refused backup stays where it was")
    }

    @Test("a rollback is refused when the backup's Team ID differs")
    func rollbackRefusedWhenBackupTeamIDDiffers() async throws {
        try await installUpdate()
        let c = try controller(verifier: FakeVerifier(error: .teamIDMismatch(expected: "AAAA", actual: "BBBB")))
        #expect(throws: UpdateError.teamIDMismatch(expected: "AAAA", actual: "BBBB")) { try c.rollbackToPrevious() }
        #expect(Fixture.marker(running) == "new")
    }

    @Test("a rollback refuses a planted backup of another app")
    func rollbackRefusesPlantedBackupOfAnotherApp() throws {
        try FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)
        let planted = Fixture.makeApp(in: root, name: "Planted", id: "org.evil.app", version: "0.1", build: 1, marker: "planted")
        try FileManager.default.moveItem(at: planted, to: backupDir.appendingPathComponent("OpenConnection-0.1-1.app"))
        let c = try controller(verifier: FakeVerifier())
        let error = #expect(throws: UpdateError.self) { try c.rollbackToPrevious() }
        #expect(error?.isBundleMismatch == true, "\(String(describing: error))")
        #expect(Fixture.marker(running) == "old")
    }

    @Test("a rollback verifies the backup before the swap")
    func rollbackVerifiesTheBackupBeforeTheSwap() async throws {
        try await installUpdate()
        let recorder = RecordingVerifier()
        _ = try controller(verifier: recorder).rollbackToPrevious()
        #expect(Fixture.marker(running) == "old")
        #expect(recorder.candidates.count == 2, "checked before the swap and again on the installed copy")
        #expect(
            recorder.candidates.first?.deletingLastPathComponent().standardizedFileURL == installDir.standardizedFileURL,
            "the first check runs on the copy of the backup next to the app, before it is swapped in")
        #expect(recorder.candidates.first?.standardizedFileURL != running.standardizedFileURL)
        #expect(recorder.candidates.last?.standardizedFileURL == running.standardizedFileURL)
    }
}
