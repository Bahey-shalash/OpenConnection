import FileSystemPort
import Foundation
import SharedTestSupport
import Testing

@testable import OpenConnectionUpdater

/// The installer: CC-UPD-04 (the admission check before the swap), DIP-UPD-03 (listings through the file-system port) and BUG-UPD-06
/// (a failed restore keeps the only copy).
struct AtomicInstallerTests {
    private let scratch = ScratchFolder("updater-installer")
    private let root: URL
    private let target: URL
    private var backupDir: URL { root.appendingPathComponent("backup") }

    init() throws {
        root = try scratch.directory()
        let installDir = root.appendingPathComponent("Applications")
        try FileManager.default.createDirectory(at: installDir, withIntermediateDirectories: true)
        target = Fixture.makeApp(in: installDir, version: "2.0", build: 20, marker: "current")
    }

    private func installer(_ fileSystem: any FileSystem = LiveFileSystem()) -> AtomicInstaller {
        AtomicInstaller(backupDirectory: backupDir, fileSystem: fileSystem)
    }
    private func newBundle(version: String = "3.0", build: Int = 30, marker: String = "new") throws -> URL {
        Fixture.makeApp(in: try scratch.directory(), version: version, build: build, marker: marker)
    }
    private func keptBackup(version: String, build: Int, marker: String) throws {
        try FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)
        let made = Fixture.makeApp(in: try scratch.directory(), version: version, build: build, marker: marker)
        try FileManager.default.moveItem(at: made, to: backupDir.appendingPathComponent("OpenConnection-\(version)-\(build).app"))
    }
    private func entries() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: backupDir.path)) ?? []).sorted() }
    private func refuse(_: URL) throws { throw UpdateError.codeSignatureInvalid("refused") }

    // MARK: the install path asks before the swap (CC-UPD-04)

    @Test("an install refused before the swap never puts the bundle at the app's path")
    func installRefusedBeforeTheSwapNeverPutsTheBundleAtTheAppsPath() throws {
        let installer = installer()
        let candidate = try newBundle()
        let refusal = UpdateError.codeSignatureInvalid("tampered after staging")
        #expect(throws: refusal) { try installer.install(new: candidate, over: target) { _ in throw refusal } }
        #expect(Fixture.marker(target) == "current")
        let siblings = try FileManager.default.contentsOfDirectory(atPath: target.deletingLastPathComponent().path)
        #expect(siblings == ["OpenConnection.app"], "no copy is left behind")
    }

    @Test("the install check runs on the copy and then on the installed bundle")
    func installCheckRunsOnTheCopyThenOnTheInstalledBundle() throws {
        let installer = installer()
        let candidate = try newBundle()
        var seen: [URL] = []
        _ = try installer.install(new: candidate, over: target) { seen.append($0) }
        #expect(seen.count == 2)
        #expect(seen.first?.standardizedFileURL != target.standardizedFileURL)
        #expect(seen.last?.standardizedFileURL == target.standardizedFileURL)
    }

    /// A crash or power cut during an install leaves a whole copy of the app beside it, hidden, and nothing else ever looks at it.
    @Test("a good install removes the copies that unfinished installs left behind")
    func goodInstallRemovesLeftCopies() throws {
        let folder = target.deletingLastPathComponent()
        let left = folder.appendingPathComponent(".OpenConnection.oc-new-0A1B2C3D")
        let others = folder.appendingPathComponent(".Other.oc-new-0A1B2C3D")
        let restore = backupDir.appendingPathComponent(".restore-0A1B2C3D.app")
        let part = backupDir.appendingPathComponent(".part-0A1B2C3D.app")
        for copy in [left, others, restore, part] { try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true) }
        _ = try installer().install(new: try newBundle(), over: target, admit: { _ in })
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == [".Other.oc-new-0A1B2C3D", "OpenConnection.app"])
        #expect(entries() == ["OpenConnection-2.0-20.app"])
    }

    // MARK: a backup folder on another volume

    /// The backup folder lies in the person's home folder, which can be on another disk than the Applications folder.
    @Test("an install keeps the previous version in a backup folder on another volume, and a restore brings it back")
    func installAndRestoreAcrossVolumes() throws {
        let files = FlakyFileSystem()
        files.otherVolume = backupDir
        let installer = installer(files)
        let receipt = try installer.install(new: try newBundle(), over: target, admit: { _ in })
        #expect(Fixture.marker(target) == "new")
        #expect(Fixture.marker(receipt.backup) == "current")
        #expect(entries() == ["OpenConnection-2.0-20.app"])
        _ = try installer.restorePrevious(over: target, admit: { _ in })
        #expect(Fixture.marker(target) == "current")
        #expect(entries() == ["OpenConnection-3.0-30.app"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: target.deletingLastPathComponent().path) == ["OpenConnection.app"])
    }

    @Test("an install is rolled back when the previous version cannot be copied to another volume")
    func failedCopyToAnotherVolumeRollsBack() throws {
        let files = FlakyFileSystem()
        files.otherVolume = backupDir
        let installer = installer(files)
        let error = #expect(throws: UpdateError.self) {
            try installer.install(new: try newBundle(), over: target) { if $0.lastPathComponent == target.lastPathComponent { files.failOn = [.copy] } }
        }
        #expect(error?.isRolledBack == true, "\(String(describing: error))")
        #expect(Fixture.marker(target) == "current")
        #expect(entries() == [])
        #expect(try FileManager.default.contentsOfDirectory(atPath: target.deletingLastPathComponent().path) == ["OpenConnection.app"])
    }

    // MARK: listings (DIP-UPD-03)

    /// Pruning is best effort: when the backup folder cannot be listed the install still succeeds and the old copies stay.
    @Test("an install succeeds and keeps old backups when the listing fails")
    func installSucceedsAndKeepsOldBackupsWhenTheListingFails() throws {
        try keptBackup(version: "0.9", build: 9, marker: "older")
        let receipt = try installer(FlakyFileSystem(failOn: [.list])).install(new: try newBundle(), over: target, admit: { _ in })
        #expect(Fixture.marker(target) == "new")
        #expect(entries() == ["OpenConnection-0.9-9.app", "OpenConnection-2.0-20.app"], "nothing was pruned")
        #expect(receipt.previous.build == 20)
    }

    /// The same install with a working listing prunes down to one backup, and it is the copy just retired even though the other
    /// folder has the newer time stamp (the old guard compared URLs that differ by a trailing slash, so it never held).
    @Test("an install keeps the just-retired version and prunes the rest")
    func installKeepsTheJustRetiredVersionAndPrunesTheRest() throws {
        try keptBackup(version: "0.9", build: 9, marker: "older")
        _ = try installer().install(new: try newBundle(), over: target, admit: { _ in })
        #expect(entries() == ["OpenConnection-2.0-20.app"])
    }

    /// A listing that fails is not "no previous version": the restore says the folder cannot be read and touches nothing.
    @Test("a restore reports a failing listing instead of no previous version")
    func restoreReportsAFailingListingInsteadOfNoPreviousVersion() throws {
        try keptBackup(version: "1.0", build: 10, marker: "previous")
        let installer = installer(FlakyFileSystem(failOn: [.list]))
        let error = #expect(throws: UpdateError.self) { try installer.restorePrevious(over: target, admit: { _ in }) }
        guard case .installFailed(let reason) = try #require(error) else {
            Issue.record("\(String(describing: error))")
            return
        }
        #expect(reason.contains("cannot be listed"), "\(reason)")
        #expect(entries() == ["OpenConnection-1.0-10.app"])
        #expect(Fixture.marker(target) == "current")
    }

    @Test("a restore without a backup folder is no previous version")
    func restoreWithoutABackupFolderIsNoPreviousVersion() {
        let installer = installer()
        #expect(throws: UpdateError.noPreviousVersion) { try installer.restorePrevious(over: target, admit: { _ in }) }
    }

    // MARK: a restore that fails keeps the only copy (BUG-UPD-06)

    /// Pins BUG-UPD-06: the restore is refused and the move back fails (the second move). The previous version is not deleted: it stays in
    /// the `.restore-*` folder, intact, and the error names both failures and the place.
    @Test("a failed move back keeps the previous version")
    func failedMoveBackKeepsThePreviousVersion() throws {
        try keptBackup(version: "1.0", build: 10, marker: "previous")
        let installer = installer(FlakyFileSystem(failMoves: [1]))
        let error = #expect(throws: UpdateError.self) { try installer.restorePrevious(over: target, admit: refuse) }
        guard case .installFailed(let reason) = try #require(error) else {
            Issue.record("\(String(describing: error))")
            return
        }
        #expect(reason.contains("refused"), "\(reason)")
        #expect(reason.contains("could not be put back"), "\(reason)")
        #expect(reason.contains(".restore-"), "\(reason)")
        let kept = entries().filter { $0.hasPrefix(".restore-") }
        #expect(kept.count == 1, "\(entries())")
        guard let name = kept.first else { return }
        #expect(Fixture.marker(backupDir.appendingPathComponent(name)) == "previous")
        #expect(Fixture.marker(target) == "current")
    }

    /// When the move back works the refusal is reported as it was and the backup is where it started, with no staging folder left.
    @Test("a refused restore puts the previous version back")
    func refusedRestorePutsThePreviousVersionBack() throws {
        try keptBackup(version: "1.0", build: 10, marker: "previous")
        let installer = installer()
        #expect(throws: UpdateError.codeSignatureInvalid("refused")) { try installer.restorePrevious(over: target, admit: refuse) }
        #expect(entries() == ["OpenConnection-1.0-10.app"])
        #expect(Fixture.marker(backupDir.appendingPathComponent("OpenConnection-1.0-10.app")) == "previous")
    }

    /// The app was quit, or the Mac lost power, while it went back: the kept version waits under its hidden name.
    @Test("a restore that was cut short can be done again")
    func restoreCutShortCanBeDoneAgain() throws {
        try keptBackup(version: "1.0", build: 10, marker: "previous")
        let hidden = backupDir.appendingPathComponent(".restore-0A1B2C3D.app")
        try FileManager.default.moveItem(at: backupDir.appendingPathComponent("OpenConnection-1.0-10.app"), to: hidden)
        let installer = installer()
        #expect(try installer.previous(for: target)?.lastPathComponent == hidden.lastPathComponent)
        _ = try installer.restorePrevious(over: target, admit: { _ in })
        #expect(Fixture.marker(target) == "previous")
        #expect(entries() == ["OpenConnection-2.0-20.app"])
    }

    @Test("a copy left by a restore that had put it in place is no previous version", arguments: [true, false])
    func leftCopyOfTheInstalledVersionIsNoPreviousVersion(isWhole: Bool) throws {
        let hidden = backupDir.appendingPathComponent(".restore-0A1B2C3D.app")
        try FileManager.default.createDirectory(at: isWhole ? backupDir : hidden, withIntermediateDirectories: true)
        if isWhole { try FileManager.default.copyItem(at: target, to: hidden) }
        #expect(try installer().previous(for: target) == nil)
    }

    /// A successful restore installs the previous version and leaves no staging folder behind.
    @Test("a successful restore leaves no staging folder")
    func successfulRestoreLeavesNoStagingFolder() throws {
        try keptBackup(version: "1.0", build: 10, marker: "previous")
        _ = try installer().restorePrevious(over: target, admit: { _ in })
        #expect(Fixture.marker(target) == "previous")
        #expect(entries().filter { $0.hasPrefix(".restore-") } == [])
    }
}
