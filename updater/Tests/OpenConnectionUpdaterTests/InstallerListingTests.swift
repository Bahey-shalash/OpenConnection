import FileSystemPort
import XCTest

@testable import OpenConnectionUpdater

/// DIP-UPD-03: the listings in `prune` and `restorePrevious` go through the file-system port, so a failing one is tested.
final class InstallerListingTests: XCTestCase {
    var root: URL!
    var target: URL!
    var backupDir: URL { root.appendingPathComponent("backup") }

    override func setUp() {
        root = Fixture.tempDir()
        let installDir = root.appendingPathComponent("Applications")
        try! FileManager.default.createDirectory(at: installDir, withIntermediateDirectories: true)
        target = Fixture.makeApp(in: installDir, version: "2.0", build: 20, marker: "current")
    }
    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func keptBackup(version: String, build: Int, marker: String) {
        try! FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)
        let made = Fixture.makeApp(in: root, version: version, build: build, marker: marker)
        try! FileManager.default.moveItem(at: made, to: backupDir.appendingPathComponent("OpenConnection-\(version)-\(build).app"))
    }
    private func entries() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: backupDir.path)) ?? []).sorted() }

    /// Pruning is best effort: when the backup folder cannot be listed the install still succeeds and the old copies stay.
    func testInstallSucceedsAndKeepsOldBackupsWhenTheListingFails() throws {
        keptBackup(version: "0.9", build: 9, marker: "older")
        let new = Fixture.makeApp(in: Fixture.tempDir(), version: "3.0", build: 30, marker: "new")
        let installer = AtomicInstaller(backupDirectory: backupDir, fileSystem: FlakyFileSystem(failOn: [.list]))
        let receipt = try installer.install(new: new, over: target, admit: { _ in })
        XCTAssertEqual(Fixture.marker(target), "new")
        XCTAssertEqual(entries(), ["OpenConnection-0.9-9.app", "OpenConnection-2.0-20.app"], "nothing was pruned")
        XCTAssertEqual(receipt.previous.build, 20)
    }

    /// The same install with a working listing prunes down to one backup, and it is the copy just retired even though the other
    /// folder has the newer time stamp (the old guard compared URLs that differ by a trailing slash, so it never held).
    func testInstallKeepsTheJustRetiredVersionAndPrunesTheRest() throws {
        keptBackup(version: "0.9", build: 9, marker: "older")
        let new = Fixture.makeApp(in: Fixture.tempDir(), version: "3.0", build: 30, marker: "new")
        _ = try AtomicInstaller(backupDirectory: backupDir, fileSystem: LiveFileSystem()).install(new: new, over: target, admit: { _ in })
        XCTAssertEqual(entries(), ["OpenConnection-2.0-20.app"])
    }

    /// A listing that fails is not "no previous version": the restore says the folder cannot be read and touches nothing.
    func testRestoreReportsAFailingListingInsteadOfNoPreviousVersion() {
        keptBackup(version: "1.0", build: 10, marker: "previous")
        let installer = AtomicInstaller(backupDirectory: backupDir, fileSystem: FlakyFileSystem(failOn: [.list]))
        XCTAssertThrowsError(try installer.restorePrevious(over: target, admit: { _ in })) { error in
            guard case UpdateError.installFailed(let reason) = error else { return XCTFail("\(error)") }
            XCTAssertTrue(reason.contains("cannot be listed"), reason)
        }
        XCTAssertEqual(entries(), ["OpenConnection-1.0-10.app"])
        XCTAssertEqual(Fixture.marker(target), "current")
    }

    func testRestoreWithoutABackupFolderIsNoPreviousVersion() {
        let installer = AtomicInstaller(backupDirectory: backupDir, fileSystem: LiveFileSystem())
        XCTAssertThrowsError(try installer.restorePrevious(over: target, admit: { _ in })) { XCTAssertEqual($0 as? UpdateError, .noPreviousVersion) }
    }
}
