import Testing

@testable import OpenConnectionKit

/// Who made an app, in words.
struct CodeSignatureInfoTests {
    @Test(
        "an app is made by its maker, not by a certificate",
        arguments: [
            ("Developer ID Application: Example Inc. (ABCDE12345)", "Example Inc."),
            ("Apple Development: A. Person (ABCDE12345)", "A. Person"),
            ("Developer ID Application: Example (Europe) Ltd (ABCDE12345)", "Example (Europe) Ltd"),
            ("Apple Mac OS Application Signing", "From the App Store"), ("Self-Signed", "Self-Signed"), ("Mine: Local", "Local")
        ])
    func appIsMadeByItsMaker(certificate: String, maker: String) {
        var signature = CodeSignatureInfo()
        signature.signer = certificate
        #expect(signature.signerDescription == maker)
    }

    /// Apple's own certificates are called things like "Software Signing", which says nothing to a person.
    @Test("a program that Apple signed itself reads as Apple's, whatever its certificate is called")
    func appleIsTheMakerOfWhatAppleSigned() {
        let signature = CodeSignatureInfo(signer: "Software Signing", appleSigned: true)
        #expect(signature.signerDescription == "Apple")
        #expect(signature.makerSentence == "By Apple")
    }
}
