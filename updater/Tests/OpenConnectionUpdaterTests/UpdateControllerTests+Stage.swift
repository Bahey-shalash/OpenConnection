import Foundation
import Testing

@testable import OpenConnectionUpdater

/// Downloading and staging an update: every refusal on the way and that nothing is left behind.
extension UpdateControllerTests {
    @Test("a download is staged as an unpacked verified app")
    func stageSuccess() async throws {
        let item = Fixture.item()
        serveDownload(item)
        let staged = try await controller().stage(item)
        #expect(try BundleInfo.read(from: staged.bundle).build == 20)
        #expect(Fixture.marker(staged.bundle) == "new")
    }

    @Test("a downgrade is refused before anything is downloaded")
    func stageDowngradeRefused() async throws {
        let item = Fixture.item(version: "0.9", build: 9)
        serveDownload(item)
        let c = try controller()
        #expect(await thrown { try await c.stage(item) } as? UpdateError == UpdateError.downgradeRefused(current: 10, offered: 9))
        #expect(!net.requests.contains { $0.url == item.downloadURL })
    }

    @Test("a bundle with a lower build than the feed claimed is refused")
    func bundleBuildLowerThanFeedClaimRefused() async throws {
        let item = Fixture.item()
        serveDownload(item)
        let c = try controller(unarchiver: FakeUnarchiver(source: newApp(version: "0.5", build: 5)))
        let error = await thrown { try await c.stage(item) } as? UpdateError
        #expect(error?.isBundleMismatch == true, "\(String(describing: error))")
    }

    @Test("a hash mismatch is refused and staging is cleaned")
    func hashMismatchRefused() async throws {
        let item = Fixture.item()
        serveDownload(item, body: Data("PAYLOAD".utf8))  // same size, different bytes
        let c = try controller()
        #expect(await thrown { try await c.stage(item) } as? UpdateError == UpdateError.hashMismatch)
        #expect(stagingItems().isEmpty, "staging not cleaned: \(stagingItems())")
    }

    @Test("an oversize download is refused and staging is cleaned")
    func oversizeRefused() async throws {
        let item = Fixture.item()
        serveDownload(item, body: Data(repeating: 1, count: 4096))
        let c = try controller()
        #expect(await thrown { try await c.stage(item) } as? UpdateError == UpdateError.oversize(limit: 7))
        #expect(stagingItems().isEmpty, "staging not cleaned: \(stagingItems())")
    }

    @Test("the global download cap is enforced")
    func globalDownloadCapRefused() async throws {
        let big = Data(repeating: 2, count: 2000)
        let item = Fixture.item(payload: big)
        serveDownload(item, body: big)
        var l = NetworkLimits()
        l.maxDownloadBytes = 1000
        let c = try controller(limits: l)
        #expect(await thrown { try await c.stage(item) } as? UpdateError == UpdateError.oversize(limit: 1000))
    }

    @Test("a truncated download is refused")
    func truncatedDownloadRefused() async throws {
        let item = Fixture.item()
        serveDownload(item, body: Data("pay".utf8))
        let c = try controller()
        #expect(await thrown { try await c.stage(item) } as? UpdateError == UpdateError.sizeMismatch(expected: 7, actual: 3))
    }

    @Test("an http download URL is refused without a request")
    func httpDownloadURLRefused() async throws {
        var item = Fixture.item()
        item.downloadURL = URL(string: "http://updates.example.org/x.zip")!
        let c = try controller()
        #expect(await thrown { try await c.stage(item) } as? UpdateError == UpdateError.insecureURL("http://updates.example.org/x.zip"))
        #expect(net.requests.isEmpty)
    }

    @Test("a download host outside the allow list is refused")
    func downloadHostOutsideAllowListRefused() async throws {
        let item = Fixture.item(host: "cdn.evil.example")
        let c = try controller()
        #expect(await thrown { try await c.stage(item) } as? UpdateError == UpdateError.disallowedHost("cdn.evil.example"))
    }

    @Test("an invalid code signature is refused and staging is cleaned")
    func codeSignatureInvalidRefused() async throws {
        let item = Fixture.item()
        serveDownload(item)
        let c = try controller(verifier: FakeVerifier(error: .codeSignatureInvalid("a sealed resource is missing")))
        #expect(await thrown { try await c.stage(item) } as? UpdateError == UpdateError.codeSignatureInvalid("a sealed resource is missing"))
        #expect(stagingItems().isEmpty, "staging not cleaned: \(stagingItems())")
    }

    @Test("a Team ID mismatch is refused")
    func teamIDMismatchRefused() async throws {
        let item = Fixture.item()
        serveDownload(item)
        let c = try controller(verifier: FakeVerifier(error: .teamIDMismatch(expected: "AAAA", actual: "BBBB")))
        #expect(await thrown { try await c.stage(item) } as? UpdateError == UpdateError.teamIDMismatch(expected: "AAAA", actual: "BBBB"))
    }

    @Test("a wrong bundle identifier is refused")
    func wrongBundleIdentifierRefused() async throws {
        let item = Fixture.item()
        serveDownload(item)
        let c = try controller(unarchiver: FakeUnarchiver(source: newApp(id: "org.other.app")))
        let error = await thrown { try await c.stage(item) } as? UpdateError
        #expect(error?.isBundleMismatch == true, "\(String(describing: error))")
    }

    @Test("an archive without an app is refused")
    func noAppInArchiveRefused() async throws {
        let item = Fixture.item()
        serveDownload(item)
        let c = try controller(unarchiver: FakeUnarchiver(source: nil))
        #expect(await thrown { try await c.stage(item) } as? UpdateError == UpdateError.noAppBundle)
    }
}
