import XCTest
import CryptoKit
import FileSystemPort
import PortsTestSupport
@testable import OpenConnectionUpdater

/// BUG-UPD-02: "Go back" installs the kept backup only after the same identity and signature admission as an update.
final class RollbackAdmissionTests: XCTestCase {
    let key = Curve25519.Signing.PrivateKey()
    var root: URL!
    var installDir: URL!
    var running: URL!
    let net = ScriptedHTTPTransport()
    var backupDir: URL { root.appendingPathComponent("backup") }

    override func setUp() {
        root = Fixture.tempDir()
        installDir = root.appendingPathComponent("Applications")
        try! FileManager.default.createDirectory(at: installDir, withIntermediateDirectories: true)
        running = Fixture.makeApp(in: installDir, version: "1.0", build: 10, marker: "old")
    }
    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    func controller(verifier: BundleVerifier) -> UpdateController {
        let cfg = UpdaterConfiguration(
            feedURL: URL(string: "https://updates.example.org/appcast.json")!, publicKey: PinnedKey(key.publicKey),
            allowedHosts: ["updates.example.org"], runningApp: running, currentVersion: Version("1.0")!,
            currentBuild: 10, operatingSystem: Version("15.4")!,
            stagingRoot: root.appendingPathComponent("staging"), backupDirectory: backupDir)
        let built = root.appendingPathComponent("built-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: built, withIntermediateDirectories: true)
        let source = Fixture.makeApp(in: built, version: "2.0", build: 20, marker: "new")
        return UpdateController(
            configuration: cfg, store: InMemoryPreferencesStore(), transport: net,
            verifier: verifier, unarchiver: FakeUnarchiver(source: source), fileSystem: LiveFileSystem(), clock: ManualClock())
    }

    /// Installs 2.0 over 1.0 with a passing verifier, so the backup folder holds 1.0.
    func installUpdate() async throws {
        let item = Fixture.item()
        net.set(item.downloadURL, .response(status: 200, body: Data("payload".utf8)))
        let c = controller(verifier: FakeVerifier())
        _ = try c.install(try await c.stage(item))
        XCTAssertEqual(Fixture.marker(running), "new")
    }

    func backups() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: backupDir.path)) ?? []).filter { !$0.hasPrefix(".") } }

    func testRollbackRefusedWhenBackupSignatureFailsAndInstalledAppUntouched() async throws {
        try await installUpdate()
        let c = controller(verifier: FakeVerifier(error: .codeSignatureInvalid("a sealed resource is missing")))
        XCTAssertThrowsError(try c.rollbackToPrevious()) { XCTAssertEqual($0 as? UpdateError, .codeSignatureInvalid("a sealed resource is missing")) }
        XCTAssertEqual(Fixture.marker(running), "new")
        XCTAssertEqual(try BundleInfo.read(from: running).build, 20)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: installDir.path), ["OpenConnection.app"])
        XCTAssertEqual(backups(), ["OpenConnection-1.0-10.app"], "the refused backup stays where it was")
    }

    func testRollbackRefusedWhenBackupTeamIDDiffers() async throws {
        try await installUpdate()
        let c = controller(verifier: FakeVerifier(error: .teamIDMismatch(expected: "AAAA", actual: "BBBB")))
        XCTAssertThrowsError(try c.rollbackToPrevious()) { XCTAssertEqual($0 as? UpdateError, .teamIDMismatch(expected: "AAAA", actual: "BBBB")) }
        XCTAssertEqual(Fixture.marker(running), "new")
    }

    func testRollbackRefusesPlantedBackupOfAnotherApp() throws {
        try FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)
        let planted = Fixture.makeApp(in: root, name: "Planted", id: "org.evil.app", version: "0.1", build: 1, marker: "planted")
        try FileManager.default.moveItem(at: planted, to: backupDir.appendingPathComponent("OpenConnection-0.1-1.app"))
        let c = controller(verifier: FakeVerifier())
        XCTAssertThrowsError(try c.rollbackToPrevious()) { guard case .bundleMismatch = $0 as? UpdateError else { return XCTFail("\($0)") } }
        XCTAssertEqual(Fixture.marker(running), "old")
    }

    func testRollbackVerifiesTheBackupBeforeTheSwap() async throws {
        try await installUpdate()
        let recorder = RecordingVerifier()
        _ = try controller(verifier: recorder).rollbackToPrevious()
        XCTAssertEqual(Fixture.marker(running), "old")
        XCTAssertEqual(recorder.candidates.count, 2, "checked before the swap and again on the installed copy")
        XCTAssertEqual(
            recorder.candidates.first?.deletingLastPathComponent().standardizedFileURL, installDir.standardizedFileURL,
            "the first check runs on the copy of the backup next to the app, before it is swapped in")
        XCTAssertNotEqual(recorder.candidates.first?.standardizedFileURL, running.standardizedFileURL)
        XCTAssertEqual(recorder.candidates.last?.standardizedFileURL, running.standardizedFileURL)
    }
}

/// Passes every check and records each candidate it saw.
final class RecordingVerifier: BundleVerifier {
    var candidates: [URL] = []
    func verify(candidate: URL, runningApp: URL) throws { candidates.append(candidate) }
}
