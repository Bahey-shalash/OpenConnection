import CryptoKit
import Foundation
import Testing

@testable import OpenConnectionUpdater

/// What the signer refuses to sign.
struct AppcastSignerTests {
    @Test("signing refuses an http download URL")
    func signingRefusesHTTPDownloadURL() {
        var item = Fixture.item()
        item.downloadURL = URL(string: "http://updates.example.org/x.zip")!
        #expect(throws: (any Error).self) { try AppcastSigner.sign(Appcast(generatedAt: Date(), items: [item]), with: Curve25519.Signing.PrivateKey()) }
    }
}
