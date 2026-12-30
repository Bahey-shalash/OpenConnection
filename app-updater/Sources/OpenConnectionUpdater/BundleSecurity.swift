import Foundation
import Security

/// Decides whether a downloaded bundle may replace the running one.
public protocol BundleVerifier {
    /// The Team ID `app` is signed with, nil when it has none. Read from the running app before anything replaces it.
    func signingTeam(of app: URL) throws -> String?
    /// Throws `codeSignatureInvalid` or `teamIDMismatch` to refuse a candidate that is not validly signed by `team`.
    func verify(candidate: URL, signedBy team: String?) throws
}

/// Real check: strict static code validation of the candidate, then its Team ID must equal the expected one, and the signature must chain
/// to Apple's CA for that Team ID (`signerRequirement`), so a matching Team ID string alone is not enough (DIP-UPD-04).
public struct SecurityBundleVerifier: BundleVerifier {
    public init() {}

    /// The requirement a bundle must satisfy: an Apple-issued certificate whose leaf names `team`. Nil when `team` is not a Team ID (ten
    /// letters and digits), so nothing but a well-formed ID is ever written into the requirement text.
    static func signerRequirement(team: String) -> String? {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        guard team.count == 10, team.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        return "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
    }

    public static func teamID(of url: URL, validate: Bool) throws -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else {
            throw UpdateError.codeSignatureInvalid("cannot open \(url.lastPathComponent)")
        }
        if validate {
            var err: Unmanaged<CFError>?
            let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
            let status = SecStaticCodeCheckValidityWithErrors(code, flags, nil, &err)
            guard status == errSecSuccess else {
                let msg = (err?.takeRetainedValue()).map { CFErrorCopyDescription($0) as String } ?? "OSStatus \(status)"
                throw UpdateError.codeSignatureInvalid(msg)
            }
        }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
            let dict = info as? [String: Any]
        else { throw UpdateError.codeSignatureInvalid("no signing information") }
        return dict[kSecCodeInfoTeamIdentifier as String] as? String
    }

    /// Fails with `codeSignatureInvalid` unless the candidate satisfies `requirement` (the anchored check on top of the Team ID comparison).
    static func requireSigner(of url: URL, requirement text: String) throws {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
            SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement
        else { throw UpdateError.codeSignatureInvalid("cannot check the signer of \(url.lastPathComponent)") }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        guard SecStaticCodeCheckValidityWithErrors(code, flags, requirement, nil) == errSecSuccess else {
            throw UpdateError.codeSignatureInvalid("\(url.lastPathComponent) is not signed by an Apple-issued certificate for the running app's Team ID")
        }
    }

    public func signingTeam(of app: URL) throws -> String? { try Self.teamID(of: app, validate: false) }

    public func verify(candidate: URL, signedBy expected: String?) throws {
        let actual = try Self.teamID(of: candidate, validate: true)
        // An unsigned running app (development build) has no Team ID: refuse rather than accept anything.
        guard let expected, let actual, expected == actual, let requirement = Self.signerRequirement(team: expected) else {
            throw UpdateError.teamIDMismatch(expected: expected, actual: actual)
        }
        try Self.requireSigner(of: candidate, requirement: requirement)
    }
}
