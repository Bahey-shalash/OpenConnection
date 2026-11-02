import FileSystemPort
import Foundation
import SharedTestSupport
import Testing

@testable import OpenConnectionUpdater

/// SRP-UPD-01, DIP-UPD-04, CC-UPD-04: one decision for "may this bundle replace the running app", asked by stage, install and rollback.
struct BundleAdmissionTests {
    private let scratch = ScratchFolder("updater-admission")
    private let root: URL
    private let running: URL

    init() throws {
        root = try scratch.directory()
        running = Fixture.makeApp(in: root, version: "1.0", build: 10)
    }

    private func admission(verifier: any BundleVerifier = FakeVerifier()) -> BundleAdmission {
        BundleAdmission(runningApp: running, currentBuild: 10, verifier: verifier)
    }
    private func bundle(id: String = "org.example.openconnection", version: String = "2.0", build: Int = 20) throws -> URL {
        let dir = root.appendingPathComponent("built-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return Fixture.makeApp(in: dir, id: id, version: version, build: build)
    }

    // MARK: ordering

    @Test("only a higher build is an upgrade")
    func onlyAHigherBuildIsAnUpgrade() {
        #expect(admission().isUpgrade(build: 11))
        #expect(!admission().isUpgrade(build: 10))
        #expect(!admission().isUpgrade(build: 9))
        #expect(throws: UpdateError.downgradeRefused(current: 10, offered: 10)) { try admission().requireUpgrade(build: 10) }
    }

    @Test("an update of the offered build and version is admitted")
    func updateOfTheOfferedBuildAndVersionIsAdmitted() throws {
        let info = try admission().admit(try bundle(), as: .update(Fixture.item()))
        #expect(info == BundleInfo(identifier: "org.example.openconnection", version: "2.0", build: 20))
    }

    @Test("an update that is not the build the feed offered is refused", arguments: [(build: 21, version: "2.0"), (build: 20, version: "2.1")])
    func updateThatIsNotTheBuildTheFeedOfferedIsRefused(build: Int, version: String) throws {
        let candidate = try bundle(version: version, build: build)
        let error = #expect(throws: UpdateError.self) { try admission().admit(candidate, as: .update(Fixture.item())) }
        #expect(error?.isBundleMismatch == true, "\(String(describing: error))")
    }

    @Test("an update without a higher build is refused even when the feed agrees", arguments: [10, 9])
    func updateWithoutAHigherBuildIsRefusedEvenWhenTheFeedAgrees(build: Int) throws {
        let candidate = try bundle(version: "2.0", build: build)
        #expect(throws: UpdateError.downgradeRefused(current: 10, offered: build)) {
            try admission().admit(candidate, as: .update(Fixture.item(build: build)))
        }
    }

    @Test("a restore may go back to an older build")
    func restoreMayGoBackToAnOlderBuild() throws {
        #expect(try admission().admit(try bundle(version: "0.9", build: 5), as: .restore).build == 5)
    }

    // MARK: identity and build-number rules

    @Test("another app is refused for both purposes")
    func anotherAppIsRefusedForBothPurposes() throws {
        let other = try bundle(id: "org.evil.app")
        for purpose in [BundleAdmission.Purpose.update(Fixture.item()), .restore] {
            let error = #expect(throws: UpdateError.self) { try admission().admit(other, as: purpose) }
            #expect(error?.isBundleMismatch == true, "\(String(describing: error))")
        }
    }

    @Test("a dotted or oversized build number is refused with the value named", arguments: ["20261029.1411", "99999999999999999999"])
    func dottedOrOversizedBuildNumberIsRefusedWithTheValueNamed(value: String) throws {
        let candidate = try bundle()
        let plist: [String: Any] = [
            "CFBundleIdentifier": "org.example.openconnection", "CFBundleShortVersionString": "2.0", "CFBundleVersion": value
        ]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: candidate.appendingPathComponent("Contents/Info.plist"))
        for purpose in [BundleAdmission.Purpose.update(Fixture.item()), .restore] {
            let error = #expect(throws: UpdateError.self) { try admission().admit(candidate, as: purpose) }
            guard case .bundleMismatch(let reason) = try #require(error) else {
                Issue.record("\(String(describing: error))")
                return
            }
            #expect(reason.contains(value), "\(reason)")
        }
    }

    // MARK: signature and Team ID

    @Test(
        "a signature or Team ID refusal of the verifier refuses both purposes",
        arguments: [UpdateError.codeSignatureInvalid("a sealed resource is missing"), .teamIDMismatch(expected: "AAAA", actual: "BBBB")])
    func signatureOrTeamIDRefusalOfTheVerifierRefusesBothPurposes(refusal: UpdateError) throws {
        for purpose in [BundleAdmission.Purpose.update(Fixture.item()), .restore] {
            let candidate = try bundle()
            #expect(throws: refusal) { try admission(verifier: FakeVerifier(error: refusal)).admit(candidate, as: purpose) }
        }
    }

    @Test("the verifier is asked last and about the candidate")
    func verifierIsAskedLastAndAboutTheRunningApp() throws {
        let recorder = RecordingVerifier()
        let candidate = try bundle()
        _ = try admission(verifier: recorder).admit(candidate, as: .restore)
        #expect(recorder.candidates == [candidate])
        let refused = CountingVerifier(passes: 0)
        let other = try bundle(id: "org.evil.app")
        #expect(throws: (any Error).self) { try admission(verifier: refused).admit(other, as: .restore) }
        #expect(refused.calls == 0, "a bundle of another app is never handed to the signature check")
    }
}
