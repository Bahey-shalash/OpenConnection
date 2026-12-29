import Foundation
import Security
import Synchronization
import os

// The one place that decides who a process is (SRP-IDN-01): the sequence of Security checks on a running code object, the facts read
// from it and every status table. `ProcessIdentityResolver` and `CodeSignatureChecker` call it and add only what is theirs (the
// resolved identity, the caches); neither runs a check of its own.

/// What one inspection of a running process established. The checks ran in a fixed order on one code object: validity, signing
/// information, validity again. `kind()` and `satisfies(_:)` ask that same object later, so they answer for the process the kernel
/// selected, never for a path or a PID.
public struct RunningCodeFacts: Sendable {
    public let subject: AuditSubject
    /// Signing and dynamic information, partial when `metadataStatus` is not zero.
    public let information: SigningInformation
    /// The first failing dynamic validity status of the two checks around the metadata read, else the final one.
    public let validationStatus: Int32
    public let metadataStatus: Int32
    /// True only when dynamic validity held before and after the metadata was read.
    public let metadataValidated: Bool
    let code: any RunningCode
    let inspector: any CodeSigningInspecting
    let auditToken: Data

    public var validity: DynamicSignatureValidity { DynamicSignatureValidity(securityStatus: validationStatus) }
    /// The path Security reports for the main executable. Nil when Security cannot read it.
    public var securityPath: String? { information.mainExecutable }

    /// The path Security reports, else the kernel's for exactly this audit token. Security returns no path when it cannot read the
    /// executable, as for a root daemon without Full Disk Access and a program under a privacy-protected folder (~/Documents, ~/Desktop,
    /// ~/Downloads). The kernel still knows the path of this process, so path rules keep working; the signature stays unvalidated.
    public func executablePath() -> (path: String?, fromKernel: Bool) {
        if let path = securityPath { return (path, false) }
        if let fallback = inspector.kernelExecutablePath(auditToken: auditToken) { return (fallback, true) }
        return (nil, false)
    }

    /// How the signature presents itself. Asks the code object for `anchor apple` and `anchor apple generic` only when it is valid.
    public func kind() -> SignatureKind {
        SignatureKind.classify(info: information, status: validationStatus) { code.validityStatus(requirement: $0) == errSecSuccess }
    }

    /// Whether the signature leads to Apple's certificates. Asks the same code object once more, and only when it was valid before and
    /// after its metadata was read. A status that says nothing about the signature, as for a process that just exited, stays unevaluated.
    public func developerTrust() -> DeveloperTrust {
        switch validity {
        case .unsigned, .invalid: return .untrusted
        case .unknown: return .notEvaluated
        case .valid: break
        }
        guard metadataValidated else { return .notEvaluated }
        if information.isAdHoc { return .untrusted }
        switch RequirementOutcome(securityStatus: code.validityStatus(requirement: CodeRequirementText.anchorAppleGeneric)) {
        case .satisfied: return .trusted
        case .unsatisfied: return .untrusted
        default: return .notEvaluated
        }
    }

    /// The identity facts of the running code with `requirement`, the designated requirement of its file when known.
    public func identity(designatedRequirement requirement: String?) -> CodeIdentityFacts {
        CodeIdentityFacts(information, requirement: requirement, kind: kind())
    }

    /// The code on disk behind the running code. Throws `guestLookupFailed` with Security's status.
    public func staticCode() throws(IdentityResolutionError) -> any StaticCode { try code.staticCode() }
}

/// Reads and classifies code signatures through the `CodeSigningInspecting` port.
public struct CodeIdentityInspector: Sendable {
    /// `CS_PLATFORM_BINARY` (kern/cs_blobs.h).
    private static let platformBinaryFlag: UInt32 = 0x0400_0000

    private let signing: any CodeSigningInspecting
    private let platformMark: PlatformMarkGate

    public init(signing: any CodeSigningInspecting) { self.init(signing: signing, warn: PlatformMarkGate.log) }

    init(signing: any CodeSigningInspecting, warn: @escaping @Sendable (String) -> Void) {
        self.signing = signing
        platformMark = PlatformMarkGate(signing: signing, mark: Self.platformBinaryFlag, warn: warn)
    }

    // MARK: running process

    /// Parses the token, looks the process up with the full audit token (pid and pid version, no pid fallback), validates it, reads its
    /// signing information and validates it again, all on the one code object. Throws for a malformed token or a failed lookup; an
    /// invalid signature is a status in the facts. Provenance of the token is the caller's duty.
    public func inspect(auditToken: Data) throws(IdentityResolutionError) -> RunningCodeFacts {
        let subject = try AuditProcessIdentity.inspectToken(auditToken)
        let code = try signing.runningCode(auditToken: auditToken)
        let initial = code.validityStatus(requirement: nil)
        let (information, metadataStatus) = code.signingInformation()
        let final = code.validityStatus(requirement: nil)
        let validated = initial == errSecSuccess && final == errSecSuccess && metadataStatus == errSecSuccess
        return RunningCodeFacts(
            subject: subject, information: information, validationStatus: initial == errSecSuccess ? final : initial, metadataStatus: metadataStatus,
            metadataValidated: validated, code: code, inspector: signing, auditToken: auditToken)
    }

    /// Evaluates `requirement` against the running process behind `auditToken`. The process must first pass dynamic validation; a modified
    /// process satisfies nothing. `memoize` runs `compute` at most once per executable and CDHash, as the caller's cache allows.
    public func evaluate(
        requirement text: String, auditToken: Data, memoize: (_ path: String, _ cdHash: Data, _ compute: () -> RequirementOutcome) -> RequirementOutcome
    ) throws(IdentityResolutionError) -> RequirementOutcome {
        guard signing.isWellFormedRequirement(text) else { return .malformedRequirement(status: errSecCSReqInvalid) }
        _ = try AuditProcessIdentity.inspectToken(auditToken)
        let code = try signing.runningCode(auditToken: auditToken)
        let validity = code.validityStatus(requirement: nil)
        guard validity == errSecSuccess else { return RequirementOutcome(securityStatus: validity) }
        let (information, _) = code.signingInformation()
        guard let cdHash = information.uniqueHash, let path = information.mainExecutable else { return .indeterminate(status: errSecCSInfoPlistFailed) }
        return memoize(path, cdHash) { RequirementOutcome(securityStatus: code.validityStatus(requirement: text)) }
    }

    /// Whether the running code behind `auditToken` is Apple's: it passes dynamic validation, and either satisfies `anchor apple` or the
    /// kernel marks it a platform binary (`CS_PLATFORM_BINARY` in the dynamic code status, set by the kernel, not by the file). The mark
    /// counts only while the kernel does not also put it on our own process (see `PlatformMarkGate`). Any failure to look the code up,
    /// validate it or read its status answers false, so an unknown program is never taken for Apple's. A modified process fails validation
    /// and answers false. The path is never consulted. Provenance of the token is the caller's duty.
    public func isAppleProgram(auditToken: Data) -> Bool {
        guard (try? AuditProcessIdentity.inspectToken(auditToken)) != nil, let code = try? signing.runningCode(auditToken: auditToken),
            code.validityStatus(requirement: nil) == errSecSuccess
        else { return false }
        if code.validityStatus(requirement: CodeRequirementText.anchorApple) == errSecSuccess {
            return code.validityStatus(requirement: nil) == errSecSuccess
        }
        let (information, status) = code.signingInformation()
        let flags = information.dynamicStatus ?? 0
        return status == errSecSuccess && flags & Self.platformBinaryFlag != 0 && platformMark.counts()
            && code.validityStatus(requirement: nil) == errSecSuccess
    }

    // MARK: code on disk

    /// Creates the static code object for `path`. Throws `guestLookupFailed` with Security's status.
    public func staticCode(atPath path: String) throws(IdentityResolutionError) -> any StaticCode { try signing.staticCode(atPath: path) }

    /// Whether `text` is a well-formed code requirement.
    public func isWellFormedRequirement(_ text: String) -> Bool { signing.isWellFormedRequirement(text) }

    /// Validity, kind, identity and hashes of code on disk, checked to `depth`.
    public func facts(of staticCode: any StaticCode, path: String, depth: StaticCheckDepth) -> StaticCodeFacts {
        let status = staticCode.validityStatus(depth: depth, requirement: nil)
        let information = staticCode.signingInformation()
        let kind = SignatureKind.classify(info: information, status: status) { staticCode.validityStatus(depth: depth, requirement: $0) == errSecSuccess }
        var hashes = information.cdHashes
        if let unique = information.uniqueHash, !hashes.contains(unique) { hashes.append(unique) }
        return StaticCodeFacts(
            path: path, facts: CodeIdentityFacts(information, requirement: staticCode.designatedRequirement(), kind: kind), cdHashes: hashes,
            validity: DynamicSignatureValidity(securityStatus: status), validationStatus: status, resourcesValidated: depth == .full)
    }

    /// The outcome of `text` against code on disk, given the memoizer of the caller (see `evaluate(requirement:auditToken:memoize:)`).
    public func evaluate(
        requirement text: String, staticCode: any StaticCode, path: String, depth: StaticCheckDepth,
        memoize: (_ path: String, _ cdHash: Data, _ compute: () -> RequirementOutcome) -> RequirementOutcome
    ) -> RequirementOutcome {
        let information = staticCode.signingInformation()
        let compute = { RequirementOutcome(securityStatus: staticCode.validityStatus(depth: depth, requirement: text)) }
        guard let cdHash = information.uniqueHash else { return compute() }
        return memoize(information.mainExecutable ?? path, cdHash, compute)
    }
}

/// Whether the kernel's platform-binary mark says anything on this Mac. It is needed: Apple's cryptex programs, such as Safari's WebKit
/// helpers, run marked and fail `anchor apple` on disk. But with signature enforcement off (`amfi_get_out_of_my_way`) the kernel puts it on
/// every process, ad hoc signed ones included. We are never Apple's, so a mark on our own process means it is on everything.
private final class PlatformMarkGate: Sendable {
    private struct State {
        var own: UInt32?
        var warned = false
    }

    private let signing: any CodeSigningInspecting
    private let mark: UInt32
    private let warn: @Sendable (String) -> Void
    private let state = Mutex(State())

    init(signing: any CodeSigningInspecting, mark: UInt32, warn: @escaping @Sendable (String) -> Void) {
        self.signing = signing
        self.mark = mark
        self.warn = warn
    }

    static let log: @Sendable (String) -> Void = { message in
        Logger(subsystem: "local.openconnection", category: "identity").warning("\(message, privacy: .public)")
    }

    /// Reads our own status on first use and keeps it; a failed read trusts nothing and is tried again. Warns the first time it says no.
    func counts() -> Bool {
        state.withLock { state in
            state.own = state.own ?? signing.ownDynamicStatus()
            let trusted = state.own.map { $0 & mark == 0 } ?? false
            if !trusted, !state.warned {
                state.warned = true
                warn(
                    state.own == nil
                        ? "Apple's platform-binary mark is ignored: our own code signing status cannot be read"
                        : "Apple's platform-binary mark is ignored: the kernel puts it on every process (signature enforcement is off)")
            }
            return trusted
        }
    }
}

// MARK: status tables (the only ones in the package)

extension DynamicSignatureValidity {
    /// Classification used for dynamic and static validity alike.
    init(securityStatus status: OSStatus) {
        switch status {
        case errSecSuccess: self = .valid
        case errSecCSUnsigned: self = .unsigned
        case errSecCSSignatureFailed, errSecCSBadResource, errSecCSResourcesInvalid, errSecCSReqFailed,
            errSecCSStaticCodeChanged, errSecCSSignatureInvalid, errSecCSResourceRulesInvalid, errSecCSBadObjectFormat:
            self = .invalid
        default: self = .unknown
        }
    }
}

extension RequirementOutcome {
    /// The outcome of a validity check made against a requirement.
    init(securityStatus status: OSStatus) {
        switch status {
        case errSecSuccess: self = .satisfied
        case errSecCSReqFailed, errSecCSUnsigned, errSecCSSignatureFailed, errSecCSBadResource, errSecCSResourcesInvalid,
            errSecCSStaticCodeChanged, errSecCSSignatureInvalid, errSecCSResourceRulesInvalid, errSecCSBadObjectFormat:
            self = .unsatisfied(status: status)
        default: self = .indeterminate(status: status)
        }
    }
}

extension CodeIdentityFacts {
    init(_ information: SigningInformation, requirement: String?, kind: SignatureKind) {
        self.init(
            identifier: information.identifier, teamIdentifier: information.teamIdentifier, cdHash: information.uniqueHash, designatedRequirement: requirement,
            kind: kind, isPlatformBinary: information.isPlatformBinary, signingFlags: information.flags)
    }
}

extension SignatureKind {
    /// The kind from signing information and a validity status. `anchored` answers whether the code satisfies a requirement text.
    static func classify(info: SigningInformation, status: OSStatus, anchored: (String) -> Bool) -> SignatureKind {
        if status == errSecCSUnsigned { return .unsigned }
        if info.isAdHoc { return status == errSecSuccess ? .adHoc : .invalid }
        guard status == errSecSuccess else {
            // A status the table does not name says nothing about the signature: never report it as unsigned.
            return DynamicSignatureValidity(securityStatus: status) == .invalid ? .invalid : .unknown
        }
        if anchored(CodeRequirementText.anchorApple) { return .apple }
        if anchored(CodeRequirementText.anchorAppleGeneric) { return .developer }
        return .otherAnchor
    }
}
