import Foundation
import Security
import ProcessIdentityBoundary

/// Tells the service whether the process behind an admitted flow is still running. The answer comes from the
/// flow's own process-instance identity (the full audit token), never from a client claim.
public protocol ProcessLivenessChecking: Sendable {
    /// `true` while the process instance exists, `false` once it has ended, `nil` when the identity is unusable or
    /// the answer is unknown. Only a definite `false` lets a prompt be cancelled.
    func isAlive(instanceID: String) -> Bool?
}

/// Production check. `ProcessIdentity.instanceID` is `audit-token:` plus the base64 audit token. The kernel resolves
/// a dynamic code object from the whole token (pid and pid version), so a process that ended, or whose pid was
/// reused, no longer resolves (`errSecCSNoSuchCode`, or the UNIX error for a pid that no longer exists). There is no pid fallback. Any other
/// failure reports unknown.
public struct AuditTokenLiveness: ProcessLivenessChecking {
    public init() {}
    public func isAlive(instanceID: String) -> Bool? {
        let prefix = "audit-token:"
        guard instanceID.hasPrefix(prefix), let token = Data(base64Encoded: String(instanceID.dropFirst(prefix.count))),
            token.count == AuditProcessIdentity.auditTokenByteCount, (try? AuditProcessIdentity.inspectToken(token)) != nil
        else { return nil }
        var code: SecCode?
        let status = SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit as String: token] as CFDictionary, SecCSFlags(), &code)
        if status == errSecSuccess { return code != nil ? true : nil }
        // No process with that pid at all comes back as a UNIX error (100000 + ESRCH); a pid that exists with another pid
        // version (reuse) as errSecCSNoSuchCode. Both mean this process instance is gone.
        if status == errSecCSNoSuchCode || status == OSStatus(100_000 + ESRCH) { return false }
        return nil
    }
}
