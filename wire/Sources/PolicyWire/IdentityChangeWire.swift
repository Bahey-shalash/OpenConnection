import Foundation
import ProcessIdentityBoundary

// Application change protection: what a prompt shows and the replies to it (27 October 2026). The store itself is
// `CodeRequirementStore` in PolicyService.

/// A requirement the service stored for an executable, with the identity it was taken from.
public struct CodeRequirementRecord: Codable, Equatable, Sendable {
    public var key: String
    public var path: String
    /// Text of the designated requirement of the process when it was stored. Parsed before it is ever saved or used.
    public var requirement: String
    public var identifier: String?
    public var teamIdentifier: String?
    public var cdHash: Data?
    public var signatureKind: SignatureKind
    public var createdAt: Date
    public var updatedAt: Date
    /// How often a person accepted a modification.
    public var acceptedModifications: Int
    public init(
        key: String, path: String, requirement: String, identifier: String? = nil, teamIdentifier: String? = nil, cdHash: Data? = nil,
        signatureKind: SignatureKind, createdAt: Date, updatedAt: Date, acceptedModifications: Int
    ) {
        self.key = key
        self.path = path
        self.requirement = requirement
        self.identifier = identifier
        self.teamIdentifier = teamIdentifier
        self.cdHash = cdHash
        self.signatureKind = signatureKind
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.acceptedModifications = acceptedModifications
    }
}

// MARK: What a prompt shows

public enum IdentityIssue: String, Codable, Sendable {
    /// The base reason: the stored requirement is not satisfied.
    case requirementNotSatisfied
    case becameUnsigned, becameAdHoc, signatureInvalid
    /// The stored requirement was anchored in Apple's root and the code no longer is.
    case leftAppleSigning
    case teamChanged, identifierChanged
    /// The code directory hash differs (informational: a normal update changes it too).
    case codeHashChanged
    /// The file on disk is not the code that runs.
    case fileChangedSinceLaunch
    /// The code could not be inspected, so it cannot be shown to satisfy the requirement.
    case couldNotBeChecked
}
public enum IdentityRole: String, Codable, Sendable { case process, helper }
/// "The program has been modified!" or "Suspicious process!" (private research notes section 4.4).
public enum IdentitySeverity: String, Codable, Sendable { case modified, suspicious }

public struct StoredIdentity: Codable, Equatable, Sendable {
    public var identifier: String?
    public var teamIdentifier: String?
    public var cdHash: Data?
    public var signatureKind: SignatureKind
    public var requirement: String
    public var storedAt: Date
    public init(
        identifier: String? = nil, teamIdentifier: String? = nil, cdHash: Data? = nil, signatureKind: SignatureKind, requirement: String, storedAt: Date
    ) {
        self.identifier = identifier
        self.teamIdentifier = teamIdentifier
        self.cdHash = cdHash
        self.signatureKind = signatureKind
        self.requirement = requirement
        self.storedAt = storedAt
    }
}
public struct CurrentIdentity: Codable, Equatable, Sendable {
    public var identifier: String?
    public var teamIdentifier: String?
    public var cdHash: Data?
    public var signatureKind: SignatureKind
    public var designatedRequirement: String?
    public var validity: DynamicSignatureValidity
    public init(
        identifier: String? = nil, teamIdentifier: String? = nil, cdHash: Data? = nil, signatureKind: SignatureKind, designatedRequirement: String? = nil,
        validity: DynamicSignatureValidity
    ) {
        self.identifier = identifier
        self.teamIdentifier = teamIdentifier
        self.cdHash = cdHash
        self.signatureKind = signatureKind
        self.designatedRequirement = designatedRequirement
        self.validity = validity
    }
}
public struct IdentitySubject: Codable, Equatable, Sendable {
    public var role: IdentityRole
    public var path: String
    public var stored: StoredIdentity
    /// nil when the code could not be inspected.
    public var current: CurrentIdentity?
    public var issues: [IdentityIssue]
    /// Whether "Accept Modification" can work: the code passes dynamic validation and has a designated requirement.
    public var acceptable: Bool
    public init(role: IdentityRole, path: String, stored: StoredIdentity, current: CurrentIdentity? = nil, issues: [IdentityIssue], acceptable: Bool) {
        self.role = role
        self.path = path
        self.stored = stored
        self.current = current
        self.issues = issues
        self.acceptable = acceptable
    }
}
/// Carried by a `Prompt` whose flow was sent to the alert because a stored requirement is not satisfied.
public struct IdentityChange: Codable, Equatable, Sendable {
    public var severity: IdentitySeverity
    public var subjects: [IdentitySubject]
    public init(severity: IdentitySeverity, subjects: [IdentitySubject]) {
        self.severity = severity
        self.subjects = subjects
    }
}

// MARK: Wire

public enum IdentityChangeAction: String, Codable, Sendable {
    /// Store the process's current designated requirement instead of the old one, then decide the flow normally.
    case acceptModification
    /// Create an extra-high-priority deny rule for the executable and deny the flow.
    case denyAnyConnection
    /// Forget the stored requirement so the executable is no longer checked, then decide the flow normally.
    case disableIdentityCheck
}
/// `resolveIdentityChange(payload:)`. "Cancel" of the sub-panel needs no call.
public struct IdentityChangeReply: Codable, Sendable {
    @RequestVersion public var version = WireVersion.agent
    public var token: UUID
    public var action: IdentityChangeAction
    public init(token: UUID, action: IdentityChangeAction) {
        self.token = token
        self.action = action
    }
}
public struct IdentityChangeResult: Codable, Sendable {
    public var action: IdentityChangeAction
    /// Set when the flow was finished: by the deny, or by the normal policy once the check no longer stands in the way.
    public var decision: ServiceDecision?
    /// Set when the normal policy still asks. It is the same prompt (same token), now without `identityChange`.
    public var prompt: Prompt?
    /// Requirements that changed (accept) .
    public var records: [CodeRequirementRecord]
    /// Keys whose requirement was removed (disable).
    public var removedKeys: [String]
    /// The deny rule (denyAnyConnection).
    public var ruleID: String?
    /// Why the deny rule was not stored although the flow was denied.
    public var ruleError: String?
    public init(
        action: IdentityChangeAction, decision: ServiceDecision? = nil, prompt: Prompt? = nil, records: [CodeRequirementRecord], removedKeys: [String],
        ruleID: String? = nil, ruleError: String? = nil
    ) {
        self.action = action
        self.decision = decision
        self.prompt = prompt
        self.records = records
        self.removedKeys = removedKeys
        self.ruleID = ruleID
        self.ruleError = ruleError
    }
}
/// `removeCodeRequirement(payload:)`.
public struct CodeRequirementRemoval: Codable, Sendable {
    @RequestVersion public var version = WireVersion.agent
    public var key: String
    public init(key: String) { self.key = key }
}
