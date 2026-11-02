import Testing

@testable import OpenConnectionKit

/// Which installed apps start ticked in the sheet: those with a signature worth trusting.
extension InstalledAppsAllowingTests {
    @Test("a signed app starts ticked and an unsigned one does not")
    func signedAppStartsTickedAndAnUnsignedOneDoesNot() {
        var signed = CodeSignatureInfo()
        signed.signer = "Developer ID Application: Example"
        var platform = CodeSignatureInfo()
        platform.platformBinary = true
        var adHoc = CodeSignatureInfo()
        adHoc.adHoc = true
        #expect(!InstalledAppsAllowing.startsChosen(nil))
        #expect(InstalledAppsAllowing.startsChosen(signed))
        #expect(InstalledAppsAllowing.startsChosen(platform))
        #expect(!InstalledAppsAllowing.startsChosen(adHoc))
    }
}
