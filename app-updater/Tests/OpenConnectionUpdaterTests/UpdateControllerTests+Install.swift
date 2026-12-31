import Foundation
import Testing

@testable import OpenConnectionUpdater

/// Installing a staged update: the swap, its fallback and every way it rolls back or leaves the app untouched.
extension UpdateControllerTests {
    private func installedFolderEntries() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: installDir.path) }

    @Test("an install replaces the app and keeps the previous version")
    func installReplacesAndKeepsPrevious() async throws {
        let item = Fixture.item()
        serveDownload(item)
        let c = try controller()
        let receipt = try c.install(try await c.stage(item))
        #expect(Fixture.marker(running) == "new")
        #expect(receipt.previous.build == 10)
        #expect(Fixture.marker(receipt.backup) == "old")
        #expect(stagingItems().isEmpty, "staging not cleaned: \(stagingItems())")
        #expect(try installedFolderEntries() == ["OpenConnection.app"], "no temp siblings may remain")
    }

    /// The configuration holds the build the app was launched with, which after an install is no longer the one on disk.
    @Test("an installed update is not offered again before the app is reopened, so the kept previous version stays")
    func installedUpdateIsNotOfferedAgainBeforeTheAppIsReopened() async throws {
        let item = Fixture.item()
        serveFeed([item])
        serveDownload(item)
        let c = try controller()
        _ = try c.install(try await c.stage(item))
        #expect(try await c.checkForUpdate(force: true) == .upToDate)
        #expect(await thrown { _ = try await c.stage(item) } as? UpdateError == UpdateError.downgradeRefused(current: 20, offered: 20))
        #expect(c.previousVersion()?.build == 10)
    }

    @Test("an install rolls back when the post-install verification fails")
    func rollbackWhenPostInstallVerificationFails() async throws {
        let item = Fixture.item()
        serveDownload(item)
        let c = try controller(verifier: CountingVerifier(passes: 2))  // staging and the copy before the swap pass, installed copy fails
        let staged = try await c.stage(item)
        let error = #expect(throws: UpdateError.self) { try c.install(staged) }
        #expect(error?.isRolledBack == true, "\(String(describing: error))")
        #expect(Fixture.marker(running) == "old")
        #expect(try BundleInfo.read(from: running).build == 10)
        #expect(try installedFolderEntries() == ["OpenConnection.app"])
    }

    @Test("an install refused on the copy before the swap leaves the app untouched")
    func installRefusedOnTheCopyBeforeTheSwapLeavesTheAppUntouched() async throws {
        let item = Fixture.item()
        serveDownload(item)
        let c = try controller(verifier: CountingVerifier(passes: 1))  // staging passes, the copy about to be swapped in fails
        let staged = try await c.stage(item)
        #expect(throws: UpdateError.codeSignatureInvalid("installed copy")) { try c.install(staged) }
        #expect(Fixture.marker(running) == "old")
        #expect(try installedFolderEntries() == ["OpenConnection.app"])
        #expect(stagingItems().isEmpty, "staging not cleaned: \(stagingItems())")
    }

    /// After the swap the running app's path holds the new bundle, so reading the expected Team ID there compared it with itself.
    @Test("a bundle of another team that takes the admitted one's place before the swap is rolled back")
    func bundleOfAnotherTeamThatTakesTheAdmittedOnesPlaceIsRolledBack() async throws {
        let item = Fixture.item()
        serveDownload(item)
        try TeamFileVerifier.sign(running, team: "AAAA")
        let update = try newApp()
        try TeamFileVerifier.sign(update, team: "AAAA")
        let files = FlakyFileSystem()
        let c = try controller(verifier: TeamFileVerifier(), unarchiver: FakeUnarchiver(source: update), fileSystem: files)
        let staged = try await c.stage(item)
        files.beforeSwap = { [files] in
            files.beforeSwap = nil  // the swap of the rollback is left alone
            try TeamFileVerifier.sign($0, team: "BBBB")
        }
        let error = #expect(throws: UpdateError.self) { try c.install(staged) }
        #expect(error?.isRolledBack == true, "\(String(describing: error))")
        #expect(Fixture.marker(running) == "old")
        #expect(try installedFolderEntries() == ["OpenConnection.app"])
    }

    @Test("an unsupported swap falls back to renames")
    func swapUnsupportedFallsBackToRenames() async throws {
        let item = Fixture.item()
        serveDownload(item)
        let c = try controller(fileSystem: FlakyFileSystem(failOn: [.swap]))
        let receipt = try c.install(try await c.stage(item))
        #expect(Fixture.marker(running) == "new")
        #expect(Fixture.marker(receipt.backup) == "old")
    }

    @Test("the fallback rolls back when the second rename fails")
    func fallbackRollsBackWhenSecondRenameFails() async throws {
        let item = Fixture.item()
        serveDownload(item)
        let c = try controller(fileSystem: FlakyFileSystem(failOn: [.swap], failMoves: [1]))  // move #0 target->backup ok, #1 sibling->target fails
        let staged = try await c.stage(item)
        #expect(throws: (any Error).self) { try c.install(staged) }
        #expect(Fixture.marker(running) == "old")
        #expect(try installedFolderEntries() == ["OpenConnection.app"])
    }

    @Test("an install rolls back when retiring the old copy fails")
    func rollbackWhenRetiringOldCopyFails() async throws {
        let item = Fixture.item()
        serveDownload(item)
        let c = try controller(fileSystem: FlakyFileSystem(failMoves: [0]))  // swap ok, then moving old into the backup folder fails
        let staged = try await c.stage(item)
        let error = #expect(throws: UpdateError.self) { try c.install(staged) }
        #expect(error?.isRolledBack == true, "\(String(describing: error))")
        #expect(Fixture.marker(running) == "old")
    }

    @Test("a copy failure leaves the install untouched")
    func copyFailureLeavesInstallUntouched() async throws {
        let item = Fixture.item()
        serveDownload(item)
        let c = try controller(fileSystem: FlakyFileSystem(failOn: [.copy]))
        let staged = try await c.stage(item)
        #expect(throws: (any Error).self) { try c.install(staged) }
        #expect(Fixture.marker(running) == "old")
        #expect(try installedFolderEntries() == ["OpenConnection.app"])
    }

    @Test("only one previous version is kept")
    func onlyOnePreviousVersionKept() async throws {
        let c1 = try controller()
        let i1 = Fixture.item()
        serveDownload(i1)
        _ = try c1.install(try await c1.stage(i1))
        // second update 2.0 -> 3.0
        var cfg = c1.configuration
        cfg.currentBuild = 20
        cfg.currentVersion = Version("2.0")!
        let c2 = UpdateController(
            configuration: cfg, store: store, transport: net, verifier: FakeVerifier(),
            unarchiver: FakeUnarchiver(source: try newApp(version: "3.0", build: 30)))
        let i2 = Fixture.item(version: "3.0", build: 30)
        serveDownload(i2)
        _ = try c2.install(try await c2.stage(i2))
        let kept = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("backup").path)
        #expect(kept.count == 1)
        #expect(kept[0].contains("2.0-20"), "\(kept)")
    }
}
