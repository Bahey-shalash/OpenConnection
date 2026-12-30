import AuditTokenSupport
import Foundation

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
/// Whether the running code's certificate chain leads to Apple: Apple's own code, the App Store, or a developer Apple issued a
/// certificate to. It says who signed, not that the program is safe or notarised.
public enum DeveloperTrust: String, Codable, Sendable {
    /// The check could not be made, so nothing may rely on either answer.
    case notEvaluated
    case trusted
    /// Unsigned, ad hoc, modified, or signed with a certificate Apple did not issue. Its team identifier is only a claim.
    case untrusted
}

public struct SignatureAssessment: Codable, Sendable {
    /// Valid means SecCodeCheckValidity succeeded, whoever signed the code; `developerTrust` says whether Apple issued the certificate.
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

    /// What is left to say about a process whose code could not be looked up (`status`): whose it is and perhaps its path. Nothing in it
    /// satisfies a rule about a signature.
    public static func unidentified(subject: AuditSubject, executablePath: String?, status: Int32, resolvedAt: Date) -> ResolvedProcessIdentity {
        ResolvedProcessIdentity(
            subject: subject, executablePath: executablePath, codeIdentifier: nil, teamIdentifier: nil, codeDirectoryHash: nil, dynamicCodeStatus: nil,
            signature: SignatureAssessment(
                validity: .unknown, validationStatus: status, developerTrust: .notEvaluated, metadataStatus: status,
                metadataValidatedAgainstRunningCode: false),
            resolvedAt: resolvedAt, limitations: ["The running code could not be looked up, so nothing is known about its signature."])
    }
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
    public static func inspectToken(_ data: Data) throws(IdentityResolutionError) -> AuditSubject {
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
    /// Forwards to `ProcessIdentityResolver.live`, the live Security adapter and system clock; a caller that needs another inspector or
    /// clock builds its own `ProcessIdentityResolver`.
    public static func resolveTrustedAuditToken(_ data: Data) throws(IdentityResolutionError) -> ResolvedProcessIdentity {
        try ProcessIdentityResolver.live.resolve(auditToken: data)
    }

    /// The kernel's executable path for the process the full audit token names. Bound to pid and pid version, so a
    /// reused PID cannot substitute another program.
    static func kernelExecutablePath(_ data: Data) -> String? { SecurityCodeSigning.shared.kernelExecutablePath(auditToken: data) }
}
