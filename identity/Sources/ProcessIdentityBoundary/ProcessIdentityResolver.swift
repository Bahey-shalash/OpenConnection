import Clocks
import Foundation
import Security

/// Resolves the process behind a trusted audit token (DIP-IDN-01). Consumers depend on this port; the live adapter is
/// `ProcessIdentityResolver` over `SecurityCodeSigning`, and tests inject a resolver over `FakeCodeSigning` or their own fake.
public protocol ProcessIdentityResolving: Sendable {
    /// Resolve only OS-provided NE tokens or tokens obtained from authenticated Mach/XPC metadata. Throws `IdentityResolutionError`
    /// for a malformed token or a failed guest lookup; a failed signature check is a result, never an error.
    func resolve(auditToken: Data) throws(IdentityResolutionError) -> ResolvedProcessIdentity
}

/// The identity resolver over a `CodeSigningInspecting`. The kernel selects dynamic code using the entire audit token; there is no PID fallback.
public struct ProcessIdentityResolver: ProcessIdentityResolving {
    /// The live resolver behind `AuditProcessIdentity.resolveTrustedAuditToken`: the Security adapter and the system clock. A public entry
    /// point the service reaches through a static, until the composition root injects its own.
    public static let live = ProcessIdentityResolver(inspector: SecurityCodeSigning.shared, clock: SystemClock())

    private let inspector: any CodeSigningInspecting
    private let clock: any WallClock

    public init(inspector: any CodeSigningInspecting, clock: any WallClock) {
        self.inspector = inspector
        self.clock = clock
    }

    public func resolve(auditToken data: Data) throws(IdentityResolutionError) -> ResolvedProcessIdentity {
        let subject = try AuditProcessIdentity.inspectToken(data)
        let code = try inspector.runningCode(auditToken: data)
        let initialValidity = code.validityStatus(requirement: nil)
        let (information, metadataStatus) = code.signingInformation()
        // Revalidate this dynamic code object, not a new reference obtained from a file path or PID.
        let finalValidity = code.validityStatus(requirement: nil)
        let status = initialValidity == errSecSuccess ? finalValidity : initialValidity
        let validated = initialValidity == errSecSuccess && finalValidity == errSecSuccess && metadataStatus == errSecSuccess
        var path = information.mainExecutable
        // Security returns no path when it cannot read the executable, as for a root daemon without Full Disk Access
        // and a program under a privacy-protected folder (~/Documents, ~/Desktop, ~/Downloads). The kernel still knows
        // the path of exactly this audit token's process, so path rules keep working; the signature stays unvalidated.
        var kernelPath = false
        if path == nil, let fallback = inspector.kernelExecutablePath(auditToken: data) {
            path = fallback
            kernelPath = true
        }
        return ResolvedProcessIdentity(
            subject: subject, executablePath: path, codeIdentifier: information.identifier, teamIdentifier: information.teamIdentifier,
            codeDirectoryHash: information.uniqueHash, dynamicCodeStatus: information.dynamicStatus,
            signature: SignatureAssessment(
                // One status table for this resolver and for `CodeSignatureChecker`.
                validity: DynamicSignatureValidity(securityStatus: status), validationStatus: status,
                developerTrust: .notEvaluated, metadataStatus: metadataStatus,
                metadataValidatedAgainstRunningCode: validated),
            resolvedAt: clock.now(), limitations: Self.limitations(validated: validated, kernelPath: kernelPath, pathKnown: path != nil))
    }

    private static func limitations(validated: Bool, kernelPath: Bool, pathKnown: Bool) -> [String] {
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
        if !pathKnown { limitations.append("Neither Security nor the kernel supplied an executable path; no PID-based lookup was substituted.") }
        return limitations
    }
}
