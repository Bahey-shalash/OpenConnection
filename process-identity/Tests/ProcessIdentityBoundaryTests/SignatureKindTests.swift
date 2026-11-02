import Security
import Testing

@testable import ProcessIdentityBoundary

/// Pins invariants.md K27 (BUG-IDN-01): a status the validity table does not name is `unknown` as a kind, never `unsigned`, so a process
/// that exits between the guest lookup and the validity check cannot raise a "became unsigned" alarm. A named invalid status stays
/// `invalid`, and an unsigned program stays `unsigned`.
struct SignatureKindTests {
    private static let notAnchored: @Sendable (String) -> Bool = { _ in false }
    private let info = SigningInformation()

    @Test(
        "an unnamed status is an unknown kind, not unsigned",
        arguments: [errSecCSNoSuchCode, errSecCSInfoPlistFailed, errSecCSBadBundleFormat, errSecInternalComponent, errSecIO, 13, -1, 123_456])
    func unnamedStatusIsUnknownNotUnsigned(status: OSStatus) {
        #expect(SignatureKind.classify(info: info, status: status, anchored: Self.notAnchored) == .unknown, "\(status)")
    }

    @Test(
        "a named invalid status stays invalid",
        arguments: [errSecCSSignatureFailed, errSecCSSignatureInvalid, errSecCSResourceRulesInvalid, errSecCSBadObjectFormat, errSecCSReqFailed])
    func namedInvalidStatusStaysInvalid(status: OSStatus) {
        #expect(SignatureKind.classify(info: info, status: status, anchored: Self.notAnchored) == .invalid, "\(status)")
    }

    @Test("an unsigned program stays unsigned")
    func unsignedProgramStaysUnsigned() {
        #expect(SignatureKind.classify(info: info, status: errSecCSUnsigned, anchored: Self.notAnchored) == .unsigned)
    }

    @Test("an ad hoc signature is reported as ad hoc, or as invalid when it fails with any status")
    func adHocSignatureKind() {
        let adHoc = SigningInformation(flags: UInt32(SecCodeSignatureFlags.adhoc.rawValue))
        #expect(adHoc.flags == SigningInformation.adHocFlag, "the port's constant is Security's ad hoc flag")
        #expect(SignatureKind.classify(info: adHoc, status: 123_456, anchored: Self.notAnchored) == .invalid)
        #expect(SignatureKind.classify(info: adHoc, status: errSecSuccess, anchored: Self.notAnchored) == .adHoc)
    }

    @Test("a valid signature is classified by its anchor")
    func validSignatureIsClassifiedByItsAnchor() {
        #expect(SignatureKind.classify(info: info, status: errSecSuccess, anchored: Self.notAnchored) == .otherAnchor)
        #expect(SignatureKind.classify(info: info, status: errSecSuccess, anchored: { _ in true }) == .apple)
        #expect(
            SignatureKind.classify(info: info, status: errSecSuccess, anchored: { $0 == CodeRequirementText.anchorAppleGeneric }) == .developer)
    }
}
