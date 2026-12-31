import Foundation
import ProcessIdentityBoundary
import Security

/// A clause of a contract that an implementation broke.
public struct IdentityContractFailure: Error, CustomStringConvertible {
    public let description: String
    init(_ description: String) { self.description = description }
}

private func require(_ condition: Bool, _ clause: @autoclosure () -> String) throws {
    if !condition { throw IdentityContractFailure(clause()) }
}

/// Audit tokens a test needs and does not want to build by hand. The byte offsets are those of `audit_token_t` (`val[1]` is the
/// effective user, `val[5]` the pid and `val[7]` the pid version); production code never assumes them, tests of the boundary may.
public enum AuditTokenFixtures {
    private static let userOffset = 4
    private static let pidOffset = 20
    private static let pidVersionOffset = 28

    /// A token that names no process: the pid of `token` replaced by one that cannot exist.
    public static func gone(from token: Data) -> Data { replacing(token, at: pidOffset, with: UInt32(Int32.max)) }
    /// A token for an older process with the same pid: the pid version of `token` replaced.
    public static func staleVersion(of token: Data) -> Data { replacing(token, at: pidVersionOffset, with: UInt32.max) }
    /// A well-formed token that was never issued by the kernel, for a fake that looks tokens up by their bytes.
    public static func synthetic(pid: Int32, pidVersion: UInt32 = 1, userID: UInt32 = 0) -> Data {
        let user = replacing(Data(count: AuditProcessIdentity.auditTokenByteCount), at: userOffset, with: userID)
        return replacing(replacing(user, at: pidOffset, with: UInt32(bitPattern: pid)), at: pidVersionOffset, with: pidVersion)
    }

    private static func replacing(_ token: Data, at offset: Int, with value: UInt32) -> Data {
        var copy = token
        copy.withUnsafeMutableBytes { $0.storeBytes(of: value, toByteOffset: offset, as: UInt32.self) }
        return copy
    }
}

/// What every `CodeSigningInspecting` must do, run once against the live Security adapter and once against `FakeCodeSigning`, so the fake
/// cannot drift from the real thing. `auditToken` names a process the inspector can look up (the test process itself, for the live adapter).
public enum CodeSigningContract {
    private static let wellFormed = ["anchor apple", "anchor apple generic", "identifier \"org.example.program\""]
    private static let malformed = ["", "(((", "identifier", "anchor", String(repeating: "a", count: 17 * 1024)]

    public static func verify(_ inspector: some CodeSigningInspecting, auditToken: Data) throws {
        try lookups(inspector, auditToken: auditToken)
        try requirements(inspector)
        try readings(inspector, auditToken: auditToken)
        try kernelPaths(inspector, auditToken: auditToken)
        try kernelStatus(inspector, auditToken: auditToken)
        try require(inspector.ownDynamicStatus() != nil, "the asking process can read its own dynamic status")
    }

    private static func lookups(_ inspector: some CodeSigningInspecting, auditToken: Data) throws {
        _ = try inspector.runningCode(auditToken: auditToken)
        for (name, token) in [
            ("a token that names no process", AuditTokenFixtures.gone(from: auditToken)),
            ("a stale pid version", AuditTokenFixtures.staleVersion(of: auditToken))
        ] {
            let result = Result { () throws(IdentityResolutionError) -> any RunningCode in try inspector.runningCode(auditToken: token) }
            guard case .failure(.guestLookupFailed(let status)) = result, status != errSecSuccess else {
                throw IdentityContractFailure("the lookup of \(name) must throw guestLookupFailed with a status, never fall back to the pid")
            }
        }
        let missing = Result { () throws(IdentityResolutionError) -> any StaticCode in
            try inspector.staticCode(atPath: "/nonexistent/OpenConnection-contract.app")
        }
        guard case .failure(.guestLookupFailed(let status)) = missing, status != errSecSuccess else {
            throw IdentityContractFailure("a path with no code must throw guestLookupFailed")
        }
    }

    private static func requirements(_ inspector: some CodeSigningInspecting) throws {
        for text in wellFormed { try require(inspector.isWellFormedRequirement(text), "'\(text.prefix(30))' is a well-formed requirement") }
        for text in malformed { try require(!inspector.isWellFormedRequirement(text), "'\(text.prefix(30))' (\(text.utf8.count) bytes) is not well formed") }
    }

    private static func readings(_ inspector: some CodeSigningInspecting, auditToken: Data) throws {
        let code = try inspector.runningCode(auditToken: auditToken)
        let validity = code.validityStatus(requirement: nil)
        try require(code.validityStatus(requirement: nil) == validity, "dynamic validity of the same code is stable")
        let (information, metadataStatus) = code.signingInformation()
        try require(code.signingInformation().information == information, "signing information of the same code is stable")
        guard validity == errSecSuccess, metadataStatus == errSecSuccess else { return }
        try require(information.identifier != nil && information.uniqueHash != nil, "valid code has an identifier and a CDHash")
        try require(code.validityStatus(requirement: "identifier \"no.such.program.contract\"") != errSecSuccess, "another identifier is not satisfied")
        if code.validityStatus(requirement: CodeRequirementText.anchorApple) == errSecSuccess {
            try require(code.validityStatus(requirement: CodeRequirementText.anchorAppleGeneric) == errSecSuccess, "Apple's anchor satisfies the generic one")
        }
        guard let designated = (try? code.staticCode())?.designatedRequirement() else { return }
        try require(inspector.isWellFormedRequirement(designated), "a designated requirement is well formed")
        try require(code.validityStatus(requirement: designated) == errSecSuccess, "valid code satisfies its own designated requirement")
    }

    private static func kernelPaths(_ inspector: some CodeSigningInspecting, auditToken: Data) throws {
        let path = inspector.kernelExecutablePath(auditToken: auditToken)
        try require(path?.hasPrefix("/") == true, "the kernel names an absolute path for a live process")
        try require(inspector.kernelExecutablePath(auditToken: AuditTokenFixtures.gone(from: auditToken)) == nil, "a gone process has no kernel path")
        try require(
            inspector.kernelExecutablePath(auditToken: AuditTokenFixtures.staleVersion(of: auditToken)) == nil, "a stale pid version has no kernel path")
        try require(inspector.kernelExecutablePath(auditToken: Data([1, 2, 3])) == nil, "a malformed token has no kernel path")
    }

    private static func kernelStatus(_ inspector: some CodeSigningInspecting, auditToken: Data) throws {
        let status = inspector.kernelCodeStatus(auditToken: auditToken)
        try require(status != nil, "the kernel has code status flags for a live process")
        if try inspector.runningCode(auditToken: auditToken).validityStatus(requirement: nil) == errSecSuccess {
            try require((status ?? 0) & 1 != 0, "valid code carries CS_VALID")
        }
        for (name, token) in [
            ("a gone process", AuditTokenFixtures.gone(from: auditToken)), ("a stale pid version", AuditTokenFixtures.staleVersion(of: auditToken)),
            ("a malformed token", Data([1, 2, 3])), ("a zero token", Data(count: AuditProcessIdentity.auditTokenByteCount))
        ] { try require(inspector.kernelCodeStatus(auditToken: token) == nil, "\(name) has no code status") }
    }
}

/// What every `ProcessIdentityResolving` must do, with a token the resolver can resolve.
public enum ProcessIdentityResolvingContract {
    public static func verify(_ resolver: some ProcessIdentityResolving, auditToken: Data) throws {
        let size = AuditProcessIdentity.auditTokenByteCount
        let identity = try resolver.resolve(auditToken: auditToken)
        try require(identity.subject == (try AuditProcessIdentity.inspectToken(auditToken)), "the subject is the parsed token")
        try require(identity.subject.instanceID == "audit-token:" + auditToken.base64EncodedString(), "the instance is the full token")
        try require(identity.executablePath != nil, "a live process has an executable path")
        try require(!identity.limitations.isEmpty, "the limits of the answer are stated")
        if identity.signature.validity == .valid {
            try require(identity.signature.validationStatus == errSecSuccess, "valid means status zero")
        } else {
            try require(!identity.signature.metadataValidatedAgainstRunningCode, "a failed check never upgrades the metadata")
            try require(identity.signature.developerTrust != .trusted, "code that is not valid is never trusted")
        }
        for count in [0, 1, size - 1, size + 1] {
            try expect(resolver, Data(count: count), .invalidTokenLength(expected: size, actual: count), "a token of \(count) bytes")
        }
        try expect(resolver, Data(count: size), .invalidProcessID(0), "a zero token")
        for (name, token) in [
            ("a gone process", AuditTokenFixtures.gone(from: auditToken)), ("a stale pid version", AuditTokenFixtures.staleVersion(of: auditToken))
        ] {
            let result = Result { () throws(IdentityResolutionError) -> ResolvedProcessIdentity in try resolver.resolve(auditToken: token) }
            guard case .failure(.guestLookupFailed(let status)) = result, status != errSecSuccess else {
                throw IdentityContractFailure("\(name) must fail the guest lookup, got \(result)")
            }
        }
    }

    private static func expect(_ resolver: some ProcessIdentityResolving, _ token: Data, _ expected: IdentityResolutionError, _ what: String) throws {
        let result = Result { () throws(IdentityResolutionError) -> ResolvedProcessIdentity in try resolver.resolve(auditToken: token) }
        guard case .failure(let error) = result, error == expected else { throw IdentityContractFailure("\(what) must throw \(expected), got \(result)") }
    }
}
