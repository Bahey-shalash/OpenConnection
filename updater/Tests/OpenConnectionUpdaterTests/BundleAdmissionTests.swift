import FileSystemPort
import XCTest
@testable import OpenConnectionUpdater

/// SRP-UPD-01, DIP-UPD-04, CC-UPD-04: one decision for "may this bundle replace the running app", asked by stage, install and rollback.
final class BundleAdmissionTests: XCTestCase {
    var root: URL!
    var running: URL!

    override func setUp() {
        root = Fixture.tempDir()
        running = Fixture.makeApp(in: root, version: "1.0", build: 10)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    func admission(verifier: any BundleVerifier = FakeVerifier()) -> BundleAdmission {
        BundleAdmission(runningApp: running, currentBuild: 10, verifier: verifier)
    }
    func bundle(id: String = "org.example.openconnection", version: String = "2.0", build: Int = 20) -> URL {
        let dir = root.appendingPathComponent("built-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return Fixture.makeApp(in: dir, id: id, version: version, build: build)
    }

    func installedApp(marker: String = "") -> URL {
        let dir = root.appendingPathComponent("Applications", isDirectory: true)
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return Fixture.makeApp(in: dir, version: "1.0", build: 10, marker: marker)
    }

    // MARK: ordering

    func testOnlyAHigherBuildIsAnUpgrade() {
        XCTAssertTrue(admission().isUpgrade(build: 11))
        XCTAssertFalse(admission().isUpgrade(build: 10))
        XCTAssertFalse(admission().isUpgrade(build: 9))
        XCTAssertThrowsError(try admission().requireUpgrade(build: 10)) { XCTAssertEqual($0 as? UpdateError, .downgradeRefused(current: 10, offered: 10)) }
    }

    func testAnUpdateOfTheOfferedBuildAndVersionIsAdmitted() throws {
        let info = try admission().admit(bundle(), as: .update(Fixture.item()))
        XCTAssertEqual(info, BundleInfo(identifier: "org.example.openconnection", version: "2.0", build: 20))
    }

    func testAnUpdateThatIsNotTheBuildTheFeedOfferedIsRefused() {
        for candidate in [bundle(build: 21), bundle(version: "2.1")] {
            XCTAssertThrowsError(try admission().admit(candidate, as: .update(Fixture.item()))) {
                guard case .bundleMismatch = $0 as? UpdateError else { return XCTFail("\($0)") }
            }
        }
    }

    func testAnUpdateWithoutAHigherBuildIsRefusedEvenWhenTheFeedAgrees() {
        for build in [10, 9] {
            XCTAssertThrowsError(try admission().admit(bundle(version: "2.0", build: build), as: .update(Fixture.item(build: build)))) {
                XCTAssertEqual($0 as? UpdateError, .downgradeRefused(current: 10, offered: build))
            }
        }
    }

    func testARestoreMayGoBackToAnOlderBuild() throws {
        XCTAssertEqual(try admission().admit(bundle(version: "0.9", build: 5), as: .restore).build, 5)
    }

    // MARK: identity and build-number rules

    func testAnotherAppIsRefusedForBothPurposes() {
        let other = bundle(id: "org.evil.app")
        for purpose in [BundleAdmission.Purpose.update(Fixture.item()), .restore] {
            XCTAssertThrowsError(try admission().admit(other, as: purpose)) { guard case .bundleMismatch = $0 as? UpdateError else { return XCTFail("\($0)") } }
        }
    }

    func testADottedOrOversizedBuildNumberIsRefusedWithTheValueNamed() throws {
        for value in ["20261029.1411", "99999999999999999999"] {
            let candidate = bundle()
            let plist: [String: Any] = [
                "CFBundleIdentifier": "org.example.openconnection", "CFBundleShortVersionString": "2.0", "CFBundleVersion": value
            ]
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                .write(to: candidate.appendingPathComponent("Contents/Info.plist"))
            for purpose in [BundleAdmission.Purpose.update(Fixture.item()), .restore] {
                XCTAssertThrowsError(try admission().admit(candidate, as: purpose)) { error in
                    guard case .bundleMismatch(let reason) = error as? UpdateError else { return XCTFail("\(error)") }
                    XCTAssertTrue(reason.contains(value), reason)
                }
            }
        }
    }

    // MARK: signature and Team ID

    func testASignatureOrTeamIDRefusalOfTheVerifierRefusesBothPurposes() {
        let refusals: [UpdateError] = [.codeSignatureInvalid("a sealed resource is missing"), .teamIDMismatch(expected: "AAAA", actual: "BBBB")]
        for refusal in refusals {
            for purpose in [BundleAdmission.Purpose.update(Fixture.item()), .restore] {
                XCTAssertThrowsError(try admission(verifier: FakeVerifier(error: refusal)).admit(bundle(), as: purpose)) {
                    XCTAssertEqual($0 as? UpdateError, refusal)
                }
            }
        }
    }

    func testTheVerifierIsAskedLastAndAboutTheRunningApp() throws {
        let recorder = RecordingVerifier()
        let candidate = bundle()
        _ = try admission(verifier: recorder).admit(candidate, as: .restore)
        XCTAssertEqual(recorder.candidates, [candidate])
        let refused = CountingVerifier(passes: 0)
        XCTAssertThrowsError(try admission(verifier: refused).admit(bundle(id: "org.evil.app"), as: .restore))
        XCTAssertEqual(refused.calls, 0, "a bundle of another app is never handed to the signature check")
    }

    // MARK: the install path asks it before the swap (CC-UPD-04)

    func testAnInstallRefusedBeforeTheSwapNeverPutsTheBundleAtTheAppsPath() throws {
        let installer = AtomicInstaller(backupDirectory: root.appendingPathComponent("backup"), fileSystem: LiveFileSystem())
        let target = installedApp(marker: "old")
        let candidate = bundle()
        let refusal = UpdateError.codeSignatureInvalid("tampered after staging")
        XCTAssertThrowsError(try installer.install(new: candidate, over: target) { _ in throw refusal }) { XCTAssertEqual($0 as? UpdateError, refusal) }
        XCTAssertEqual(Fixture.marker(target), "old")
        let siblings = try FileManager.default.contentsOfDirectory(atPath: target.deletingLastPathComponent().path)
        XCTAssertEqual(siblings, ["OpenConnection.app"], "no copy is left behind")
    }

    func testTheInstallCheckRunsOnTheCopyThenOnTheInstalledBundle() throws {
        let installer = AtomicInstaller(backupDirectory: root.appendingPathComponent("backup"), fileSystem: LiveFileSystem())
        let target = installedApp()
        var seen: [URL] = []
        _ = try installer.install(new: bundle(), over: target) { seen.append($0) }
        XCTAssertEqual(seen.count, 2)
        XCTAssertNotEqual(seen.first?.standardizedFileURL, target.standardizedFileURL)
        XCTAssertEqual(seen.last?.standardizedFileURL, target.standardizedFileURL)
    }

    // MARK: the anchored signer requirement (DIP-UPD-04)

    func testTheSignerRequirementIsBuiltOnlyFromAWellFormedTeamID() {
        XCTAssertEqual(
            SecurityBundleVerifier.signerRequirement(team: "MLZF7K7B5R"), "anchor apple generic and certificate leaf[subject.OU] = \"MLZF7K7B5R\"")
        for team in ["", "AAAA", "mlzf7k7b5r", "MLZF7K7B5R\" or anchor apple", "MLZF7K7B5R1"] {
            XCTAssertNil(SecurityBundleVerifier.signerRequirement(team: team), team)
        }
    }

    func testTheRealVerifierRefusesAnUnsignedBundleBeforeAnyRequirement() {
        XCTAssertThrowsError(try SecurityBundleVerifier.requireSigner(of: running, requirement: "anchor apple generic")) {
            guard case .codeSignatureInvalid = $0 as? UpdateError else { return XCTFail("\($0)") }
        }
    }
}
