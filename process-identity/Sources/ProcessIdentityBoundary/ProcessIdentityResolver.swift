import Clocks
import Foundation

/// Resolves the process behind a trusted audit token (DIP-IDN-01). Consumers depend on this port; the live adapter is
/// `ProcessIdentityResolver` over `SecurityCodeSigning`, and tests inject a resolver over `FakeCodeSigning` or their own fake.
public protocol ProcessIdentityResolving: Sendable {
    /// Resolve only OS-provided NE tokens or tokens obtained from authenticated Mach/XPC metadata. Throws `IdentityResolutionError`
    /// for a malformed token or a failed guest lookup; a failed signature check is a result, never an error.
    func resolve(auditToken: Data) throws(IdentityResolutionError) -> ResolvedProcessIdentity
    /// The path of the program in exactly this process instance, for one that `resolve` cannot look up any more: a running program can
    /// delete its own file, and Security and the kernel then name it no longer. Nil when nobody knows it.
    func lastKnownPath(auditToken: Data) -> String?
}
extension ProcessIdentityResolving {
    public func lastKnownPath(auditToken: Data) -> String? { nil }
}

/// The identity resolver over a `CodeSigningInspecting`. The kernel selects dynamic code using the entire audit token; there is no PID fallback.
public struct ProcessIdentityResolver: ProcessIdentityResolving {
    /// The live resolver behind `AuditProcessIdentity.resolveTrustedAuditToken`: the Security adapter and the system clock. A public entry
    /// point the service reaches through a static, until the composition root injects its own.
    public static let live = ProcessIdentityResolver(inspector: SecurityCodeSigning.shared, clock: SystemClock())

    private let inspector: CodeIdentityInspector
    private let kernel: any CodeSigningInspecting
    private let clock: any WallClock

    public init(inspector: any CodeSigningInspecting, clock: any WallClock) {
        self.inspector = CodeIdentityInspector(signing: inspector)
        kernel = inspector
        self.clock = clock
    }

    public func resolve(auditToken data: Data) throws(IdentityResolutionError) -> ResolvedProcessIdentity {
        let code = try inspector.inspect(auditToken: data)
        let (path, kernelPath) = code.executablePath()
        let information = code.information
        return ResolvedProcessIdentity(
            subject: code.subject, executablePath: path, codeIdentifier: information.identifier, teamIdentifier: information.teamIdentifier,
            codeDirectoryHash: information.uniqueHash, dynamicCodeStatus: information.dynamicStatus,
            signature: SignatureAssessment(
                validity: code.validity, validationStatus: code.validationStatus, developerTrust: code.developerTrust(), metadataStatus: code.metadataStatus,
                metadataValidatedAgainstRunningCode: code.metadataValidated),
            resolvedAt: clock.now(), limitations: Self.limitations(validated: code.metadataValidated, kernelPath: kernelPath, pathKnown: path != nil))
    }

    public func lastKnownPath(auditToken: Data) -> String? { kernel.kernelExecutablePath(auditToken: auditToken) }

    private static func limitations(validated: Bool, kernelPath: Bool, pathKnown: Bool) -> [String] {
        var limitations = [
            "Audit-token provenance must be authenticated by the caller; this function cannot authenticate an arbitrary Data value.",
            "Resolution is a point-in-time snapshot. Process credentials or lifetime may change afterward.",
            "Signature validity and developer trust do not establish notarization or application safety.",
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
