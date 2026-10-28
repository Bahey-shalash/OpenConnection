import Foundation
import Security
import AuditTokenSupport

public enum IdentityResolutionError: Error, Equatable, Sendable {
    case invalidTokenLength(expected: Int, actual: Int)
    case invalidProcessID(Int32)
    case selfTokenAcquisitionFailed(Int32)
    case guestLookupFailed(Int32)
}

/// These values describe token contents. Authenticate token provenance at the IPC/NE boundary.
public struct AuditSubject: Codable, Equatable, Sendable {
    public let pid: Int32
    public let pidVersion: UInt32
    public let effectiveUserID: UInt32
    public let realUserID: UInt32
    public let auditUserID: UInt32
    public let auditSessionID: UInt32
    /// Stable process-instance key derived from the full token, not PID alone.
    public let instanceID: String
}

public enum DynamicSignatureValidity: String, Codable, Sendable {
    case valid, unsigned, invalid, unknown
}
public enum DeveloperTrust: String, Codable, Sendable { case notEvaluated }

public struct SignatureAssessment: Codable, Sendable {
    /// Valid means SecCodeCheckValidity succeeded, not that this developer is trusted by policy.
    public let validity: DynamicSignatureValidity
    public let validationStatus: Int32
    public let developerTrust: DeveloperTrust
    public let metadataStatus: Int32
    /// Only true when dynamic validity succeeded both before and after metadata acquisition.
    public let metadataValidatedAgainstRunningCode: Bool
}

public struct ResolvedProcessIdentity: Codable, Sendable {
    public let subject: AuditSubject
    public let executablePath: String?
    public let codeIdentifier: String?
    public let teamIdentifier: String?
    public let codeDirectoryHash: Data?
    public let dynamicCodeStatus: UInt32?
    public let signature: SignatureAssessment
    public let resolvedAt: Date
    public let limitations: [String]
}

public enum AuditProcessIdentity {
    public static var auditTokenByteCount: Int { Int(oc_audit_token_size()) }

    /// Acquires only this process's token. It does not request another process's task port.
    public static func currentProcessAuditToken() throws -> Data {
        var token = Data(count: auditTokenByteCount)
        let result = token.withUnsafeMutableBytes { buffer in
            oc_copy_self_audit_token(buffer.baseAddress, buffer.count)
        }
        guard result == 0 else { throw IdentityResolutionError.selfTokenAcquisitionFailed(result) }
        return token
    }

    /// Parses only. A caller-supplied byte array is not proof of kernel/authenticated provenance.
    public static func inspectToken(_ data: Data) throws -> AuditSubject {
        guard data.count == auditTokenByteCount else {
            throw IdentityResolutionError.invalidTokenLength(expected: auditTokenByteCount, actual: data.count)
        }
        var summary = OC_AuditTokenSummary()
        _ = data.withUnsafeBytes { oc_audit_token_summary($0.baseAddress, $0.count, &summary) }
        guard summary.pid > 0 else { throw IdentityResolutionError.invalidProcessID(summary.pid) }
        return AuditSubject(
            pid: summary.pid, pidVersion: summary.pid_version,
            effectiveUserID: summary.effective_uid, realUserID: summary.real_uid,
            auditUserID: summary.audit_uid, auditSessionID: summary.audit_session,
            instanceID: "audit-token:" + data.base64EncodedString())
    }

    /// Resolve only OS-provided NE tokens or tokens obtained from authenticated Mach/XPC metadata.
    /// The kernel selects dynamic code using the entire audit token. There is no PID fallback.
    public static func resolveTrustedAuditToken(_ data: Data) throws -> ResolvedProcessIdentity {
        let subject = try inspectToken(data)
        var code: SecCode?
        let attributes = [kSecGuestAttributeAudit as String: data] as CFDictionary
        let lookupStatus = SecCodeCopyGuestWithAttributes(nil, attributes, SecCSFlags(), &code)
        guard lookupStatus == errSecSuccess, let code else {
            throw IdentityResolutionError.guestLookupFailed(lookupStatus)
        }

        let initialValidity = SecCodeCheckValidity(code, SecCSFlags(), nil)
        var information: CFDictionary?
        let informationFlags = SecCSFlags(rawValue: kSecCSSigningInformation | kSecCSDynamicInformation)
        let metadataStatus = oc_copy_dynamic_signing_information(code, informationFlags, &information)
        // Revalidate this dynamic SecCode, not a new reference obtained from a file path or PID.
        let finalValidity = SecCodeCheckValidity(code, SecCSFlags(), nil)
        let status = initialValidity == errSecSuccess ? finalValidity : initialValidity
        let validated = initialValidity == errSecSuccess && finalValidity == errSecSuccess && metadataStatus == errSecSuccess
        let dictionary = information as? [String: Any] ?? [:]
        var path = (dictionary[kSecCodeInfoMainExecutable as String] as? URL)?.path
        // Security returns no path when it cannot read the executable, as for a root daemon without Full Disk Access
        // and a program under a privacy-protected folder (~/Documents, ~/Desktop, ~/Downloads). The kernel still knows
        // the path of exactly this audit token's process, so path rules keep working; the signature stays unvalidated.
        var kernelPath = false
        if path == nil, let fallback = Self.kernelExecutablePath(data) {
            path = fallback
            kernelPath = true
        }
        let identifier = dictionary[kSecCodeInfoIdentifier as String] as? String
        let validity: DynamicSignatureValidity
        switch status {
        case errSecSuccess: validity = .valid
        case errSecCSUnsigned: validity = .unsigned
        case errSecCSSignatureFailed, errSecCSBadResource, errSecCSResourcesInvalid,
            errSecCSReqFailed, errSecCSStaticCodeChanged:
            validity = .invalid
        default: validity = .unknown
        }
        var limitations = [
            "Audit-token provenance must be authenticated by the caller; this function cannot authenticate an arbitrary Data value.",
            "Resolution is a point-in-time snapshot. Process credentials or lifetime may change afterward.",
            "Signature validity does not establish developer trust, notarization, or application safety.",
            "Security may read signing metadata from disk; use metadata for identity matching only when metadataValidatedAgainstRunningCode is true."
        ]
        if !validated { limitations.append("Signing metadata is partial or unvalidated and must not satisfy a signature-based allow rule.") }
        if kernelPath {
            limitations.append(
                "The executable path came from the kernel for this exact audit token (proc_pidpath_audittoken), not from Security; signing "
                    + "metadata was unavailable."
            )
        }
        if path == nil { limitations.append("Neither Security nor the kernel supplied an executable path; no PID-based lookup was substituted.") }
        return ResolvedProcessIdentity(
            subject: subject, executablePath: path, codeIdentifier: identifier,
            teamIdentifier: dictionary[kSecCodeInfoTeamIdentifier as String] as? String,
            codeDirectoryHash: dictionary[kSecCodeInfoUnique as String] as? Data,
            dynamicCodeStatus: (dictionary[kSecCodeInfoStatus as String] as? NSNumber)?.uint32Value,
            signature: SignatureAssessment(
                validity: validity, validationStatus: status,
                developerTrust: .notEvaluated, metadataStatus: metadataStatus,
                metadataValidatedAgainstRunningCode: validated),
            resolvedAt: Date(), limitations: limitations)
    }

    /// The kernel's executable path for the process the full audit token names. Bound to pid and pid version, so a
    /// reused PID cannot substitute another program.
    static func kernelExecutablePath(_ data: Data) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = data.withUnsafeBytes { raw in oc_executable_path_for_audit_token(raw.baseAddress, raw.count, &buffer, UInt32(buffer.count)) }
        guard length > 0 else { return nil }
        let path = String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return path.hasPrefix("/") ? path : nil
    }
}
