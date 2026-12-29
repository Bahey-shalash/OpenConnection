import AuditTokenSupport
import Foundation
import Security

/// The live `CodeSigningInspecting`: the only code in the identity package that calls Security.framework (and the kernel path call
/// next to it). Stateless apart from the two anchor requirements it parses once.
public final class SecurityCodeSigning: CodeSigningInspecting, @unchecked Sendable {
    /// The process-wide live adapter the package's static entry points use.
    public static let shared = SecurityCodeSigning()

    private let anchors: [String: SecRequirement]

    public init() {
        var parsed: [String: SecRequirement] = [:]
        for text in [CodeRequirementText.anchorApple, CodeRequirementText.anchorAppleGeneric] { parsed[text] = Self.parse(text) }
        anchors = parsed
    }

    public func runningCode(auditToken: Data) throws(IdentityResolutionError) -> any RunningCode {
        var code: SecCode?
        let attributes = [kSecGuestAttributeAudit as String: auditToken] as CFDictionary
        let status = SecCodeCopyGuestWithAttributes(nil, attributes, SecCSFlags(), &code)
        guard status == errSecSuccess, let code else { throw IdentityResolutionError.guestLookupFailed(status) }
        return SecurityRunningCode(code: code, inspector: self)
    }

    public func staticCode(atPath path: String) throws(IdentityResolutionError) -> any StaticCode {
        var code: SecStaticCode?
        let status = SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, SecCSFlags(), &code)
        guard status == errSecSuccess, let code else { throw IdentityResolutionError.guestLookupFailed(status) }
        return SecurityStaticCode(code: code, inspector: self)
    }

    public func isWellFormedRequirement(_ text: String) -> Bool { Self.parse(text) != nil }

    public func ownDynamicStatus() -> UInt32? {
        var code: SecCode?
        guard SecCodeCopySelf(SecCSFlags(), &code) == errSecSuccess, let code else { return nil }
        let (information, status) = SecurityRunningCode(code: code, inspector: self).signingInformation()
        return status == errSecSuccess ? information.dynamicStatus : nil
    }

    public func kernelCodeStatus(auditToken: Data) -> UInt32? {
        var status: UInt32 = 0
        return auditToken.withUnsafeBytes { oc_code_status_for_audit_token($0.baseAddress, $0.count, &status) } == 0 ? status : nil
    }

    public func kernelExecutablePath(auditToken: Data) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = auditToken.withUnsafeBytes { raw in oc_executable_path_for_audit_token(raw.baseAddress, raw.count, &buffer, UInt32(buffer.count)) }
        guard length > 0 else { return nil }
        let path = String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return path.hasPrefix("/") ? path : nil
    }

    /// The parsed requirement for `text`: the anchors from the cache, anything else parsed on demand. Nil when the text does not parse.
    fileprivate func requirement(_ text: String) -> SecRequirement? { anchors[text] ?? Self.parse(text) }

    private static func parse(_ text: String) -> SecRequirement? {
        var parsed: SecRequirement?
        guard !text.isEmpty, text.utf8.count <= 16 * 1024, SecRequirementCreateWithString(text as CFString, SecCSFlags(), &parsed) == errSecSuccess else {
            return nil
        }
        return parsed
    }

    fileprivate static func information(_ dictionary: [String: Any]) -> SigningInformation {
        SigningInformation(
            mainExecutable: (dictionary[kSecCodeInfoMainExecutable as String] as? URL)?.path,
            identifier: dictionary[kSecCodeInfoIdentifier as String] as? String,
            teamIdentifier: dictionary[kSecCodeInfoTeamIdentifier as String] as? String,
            uniqueHash: dictionary[kSecCodeInfoUnique as String] as? Data,
            cdHashes: (dictionary[kSecCodeInfoCdHashes as String] as? [Data]) ?? [],
            dynamicStatus: (dictionary[kSecCodeInfoStatus as String] as? NSNumber)?.uint32Value,
            flags: (dictionary[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value,
            isPlatformBinary: ((dictionary[kSecCodeInfoPlatformIdentifier as String] as? NSNumber)?.intValue ?? 0) != 0)
    }
}

private struct SecurityRunningCode: RunningCode, @unchecked Sendable {
    let code: SecCode
    let inspector: SecurityCodeSigning

    func validityStatus(requirement text: String?) -> Int32 {
        guard let text else { return SecCodeCheckValidity(code, SecCSFlags(), nil) }
        // An unparsable requirement is never satisfied; callers check the text with `isWellFormedRequirement` first.
        guard let requirement = inspector.requirement(text) else { return errSecCSReqInvalid }
        return SecCodeCheckValidity(code, SecCSFlags(), requirement)
    }

    func signingInformation() -> (information: SigningInformation, status: Int32) {
        var information: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation | kSecCSDynamicInformation)
        let status = oc_copy_dynamic_signing_information(code, flags, &information)
        return (SecurityCodeSigning.information(information as? [String: Any] ?? [:]), status)
    }

    func staticCode() throws(IdentityResolutionError) -> any StaticCode {
        var staticCode: SecStaticCode?
        let status = SecCodeCopyStaticCode(code, SecCSFlags(), &staticCode)
        guard status == errSecSuccess, let staticCode else { throw IdentityResolutionError.guestLookupFailed(status) }
        return SecurityStaticCode(code: staticCode, inspector: inspector)
    }
}

private struct SecurityStaticCode: StaticCode, @unchecked Sendable {
    let code: SecStaticCode
    let inspector: SecurityCodeSigning

    func path() -> String? {
        var url: CFURL?
        guard SecCodeCopyPath(code, SecCSFlags(), &url) == errSecSuccess else { return nil }
        return (url as URL?)?.path
    }

    func validityStatus(depth: StaticCheckDepth, requirement text: String?) -> Int32 {
        guard let text else { return SecStaticCodeCheckValidity(code, depth.flags, nil) }
        guard let requirement = inspector.requirement(text) else { return errSecCSReqInvalid }
        return SecStaticCodeCheckValidity(code, depth.flags, requirement)
    }

    func signingInformation() -> SigningInformation {
        var information: CFDictionary?
        _ = SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information)
        return SecurityCodeSigning.information(information as? [String: Any] ?? [:])
    }

    func designatedRequirement() -> String? {
        var requirement: SecRequirement?
        var text: CFString?
        guard SecCodeCopyDesignatedRequirement(code, SecCSFlags(), &requirement) == errSecSuccess, let requirement,
            SecRequirementCopyString(requirement, SecCSFlags(), &text) == errSecSuccess
        else { return nil }
        return text as String?
    }
}

extension StaticCheckDepth {
    fileprivate var flags: SecCSFlags {
        switch self {
        case .executableOnly: SecCSFlags(rawValue: kSecCSDoNotValidateResources | kSecCSCheckAllArchitectures)
        case .full: SecCSFlags(rawValue: kSecCSCheckAllArchitectures)
        }
    }
}
