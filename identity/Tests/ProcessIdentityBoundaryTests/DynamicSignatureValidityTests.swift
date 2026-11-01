import Security
import Testing

@testable import ProcessIdentityBoundary

/// Pins invariants.md K27 (the table half): the validity table for every status the code names, and for statuses it does not name.
struct DynamicSignatureValidityTests {
    @Test("success is valid", arguments: [errSecSuccess])
    func successIsValid(status: OSStatus) { #expect(DynamicSignatureValidity(securityStatus: status) == .valid, "\(status)") }

    @Test("the unsigned status is unsigned", arguments: [errSecCSUnsigned])
    func unsignedStatusIsUnsigned(status: OSStatus) { #expect(DynamicSignatureValidity(securityStatus: status) == .unsigned, "\(status)") }

    @Test(
        "a status that names a broken signature is invalid",
        arguments: [
            errSecCSSignatureFailed, errSecCSBadResource, errSecCSResourcesInvalid, errSecCSReqFailed, errSecCSStaticCodeChanged,
            errSecCSSignatureInvalid, errSecCSResourceRulesInvalid, errSecCSBadObjectFormat
        ])
    func brokenSignatureStatusIsInvalid(status: OSStatus) { #expect(DynamicSignatureValidity(securityStatus: status) == .invalid, "\(status)") }

    @Test(
        "a status the table does not name is unknown",
        arguments: [
            errSecCSNoSuchCode, errSecCSInfoPlistFailed, errSecCSBadBundleFormat, errSecInternalComponent, errSecIO, 13, -1, 123_456
        ])
    func unnamedStatusIsUnknown(status: OSStatus) { #expect(DynamicSignatureValidity(securityStatus: status) == .unknown, "\(status)") }
}
