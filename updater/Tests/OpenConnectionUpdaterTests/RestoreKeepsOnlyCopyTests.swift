import XCTest
import FileSystemPort
@testable import OpenConnectionUpdater

/// BUG-UPD-06: when a refused or failed restore cannot put the previous version back, the staging folder is the only copy and must survive.
final class RestoreKeepsOnlyCopyTests: XCTestCase {
    var root: URL!
    var target: URL!
    var backupDir: URL { root.appendingPathComponent("backup") }

    override func setUp() {
        root = Fixture.tempDir()
        let installDir = root.appendingPathComponent("Applications")
        try! FileManager.default.createDirectory(at: installDir, withIntermediateDirectories: true)
        target = Fixture.makeApp(in: installDir, version: "2.0", build: 20, marker: "current")
        try! FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)
        let kept = Fixture.makeApp(in: root, version: "1.0", build: 10, marker: "previous")
        try! FileManager.default.moveItem(at: kept, to: backupDir.appendingPathComponent("OpenConnection-1.0-10.app"))
    }
    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func entries() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: backupDir.path)) ?? []).sorted() }
    private func refuse(_: URL) throws { throw UpdateError.codeSignatureInvalid("refused") }

    /// Pins BUG-UPD-06: the restore is refused and the move back fails (the second move). The previous version is not deleted: it stays in
    /// the `.restore-*` folder, intact, and the error names both failures and the place.
    func testFailedMoveBackKeepsThePreviousVersion() throws {
        let installer = AtomicInstaller(backupDirectory: backupDir, fileSystem: FlakyFileSystem(failMoves: [1]))
        XCTAssertThrowsError(try installer.restorePrevious(over: target, admit: refuse)) { error in
            guard case UpdateError.installFailed(let reason) = error else { return XCTFail("\(error)") }
            XCTAssertTrue(reason.contains("refused"), reason)
            XCTAssertTrue(reason.contains("could not be put back"), reason)
            XCTAssertTrue(reason.contains(".restore-"), reason)
        }
        let kept = entries().filter { $0.hasPrefix(".restore-") }
        XCTAssertEqual(kept.count, 1, "\(entries())")
        guard let name = kept.first else { return }
        XCTAssertEqual(Fixture.marker(backupDir.appendingPathComponent(name)), "previous")
        XCTAssertEqual(Fixture.marker(target), "current")
    }

    /// When the move back works the refusal is reported as it was and the backup is where it started, with no staging folder left.
    func testRefusedRestorePutsThePreviousVersionBack() throws {
        let installer = AtomicInstaller(backupDirectory: backupDir, fileSystem: LiveFileSystem())
        XCTAssertThrowsError(try installer.restorePrevious(over: target, admit: refuse)) {
            XCTAssertEqual($0 as? UpdateError, .codeSignatureInvalid("refused"))
        }
        XCTAssertEqual(entries(), ["OpenConnection-1.0-10.app"])
        XCTAssertEqual(Fixture.marker(backupDir.appendingPathComponent("OpenConnection-1.0-10.app")), "previous")
    }

    /// A successful restore installs the previous version and leaves no staging folder behind.
    func testSuccessfulRestoreLeavesNoStagingFolder() throws {
        let installer = AtomicInstaller(backupDirectory: backupDir, fileSystem: LiveFileSystem())
        _ = try installer.restorePrevious(over: target, admit: { _ in })
        XCTAssertEqual(Fixture.marker(target), "previous")
        XCTAssertEqual(entries().filter { $0.hasPrefix(".restore-") }, [])
    }
}
