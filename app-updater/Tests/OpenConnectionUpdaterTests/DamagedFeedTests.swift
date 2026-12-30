import CryptoKit
import FileSystemPort
import Foundation
import SharedTestSupport
import Testing

@testable import OpenConnectionUpdater

/// The feed comes from the network. Whatever is done to it, it is believed only when it says exactly what was signed, and odd values in a
/// feed that was signed stop nothing.
struct DamagedFeedTests {
    private let key = Curve25519.Signing.PrivateKey()
    private let items = [Fixture.item(), Fixture.item(version: "2.1-beta.1", build: 21, channel: .beta)]

    @Test("a damaged feed is never believed to say anything else than what was signed")
    func damagedEnvelopes() throws {
        let feed = Fixture.feedData(items, key: key)
        let signed = try AppcastVerifier.verify(feed, pinned: PinnedKey(key.publicKey))
        for (round, var input) in DamagedInput.inputs(3_000).enumerated() {
            let data = round % 2 == 0 ? input.message(from: feed) : input.make(from: [feed], garbage: round % 15 == 0)
            // Spaces, and the name of a key nobody reads, may change without changing what the feed says.
            if let cast = try? AppcastVerifier.verify(data, pinned: PinnedKey(key.publicKey)) { #expect(cast == signed, "round \(round)") }
        }
    }

    @Test("odd values in a signed feed are refused or compared, and never crash the updater")
    func signedOddValues() throws {
        let payload = try Appcast.makeEncoder().encode(Appcast(generatedAt: Date(timeIntervalSince1970: 1_800_000_000), items: items))
        var believed = 0
        for var input in DamagedInput.inputs(3_000) {
            let odd = input.message(from: payload)
            let envelope = SignedAppcast(payload: odd.base64EncodedString(), signature: try key.signature(for: odd).base64EncodedString())
            guard let cast = try? AppcastVerifier.verify(try AppcastSigner.encode(envelope), pinned: PinnedKey(key.publicKey)) else { continue }
            believed += 1
            #expect(cast.items.allSatisfy { $0.downloadURL.scheme?.lowercased() == "https" && $0.size > 0 && $0.build > 0 && $0.sha256.count == 64 })
            _ = cast.items.sorted { ($0.version, $0.build) < ($1.version, $1.build) }.map(\.version.description)
        }
        #expect(believed > 100)
    }

    @Test("odd values in an app's Info.plist are refused or read, and never crash the updater")
    func damagedInfoPlists() throws {
        let scratch = ScratchFolder("updater-damaged")
        let app = Fixture.makeApp(in: try scratch.directory(), version: "2.0", build: 20)
        let plist = app.appendingPathComponent("Contents/Info.plist")
        let text = try Data(contentsOf: plist)
        let binary = try PropertyListSerialization.data(
            fromPropertyList: try PropertyListSerialization.propertyList(from: text, format: nil), format: .binary, options: 0)
        var read = 0
        try DamagedInput.forEach([text, binary], rounds: 2_000) { data, _ in
            try data.write(to: plist)
            if let info = try? BundleInfo.read(from: app) {
                read += 1
                _ = Version(info.version)
            }
        }
        #expect(read > 100)
    }
}
