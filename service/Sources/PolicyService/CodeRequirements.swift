import Foundation
import PolicyCore
import ProcessIdentityBoundary

// Application change protection: stored code requirements (27 October 2026). Original design on the evidence of
// private research notes row 21 (the vendor looks a stored `LSCodeRequirement` up by identifying
// property and checks each process of a flow against it) and private research notes section 4.4 (the four
// actions of the code-signature issue sub-panel). The vendor's file format and outcome table are not known.

/// Key under which a requirement is stored: the executable path, with the volatile part of a translocated path removed
/// so the requirement still applies after macOS moves the application. Our own choice; the clone's matcher keeps a
/// richer (and internal) key for rule lookup.
public enum ExecutableKey {
    private static let translocation = try! NSRegularExpression(pattern: #"^(?:/private)?/var/folders/(?:[^/]+/)+?AppTranslocation/[0-9A-Fa-f-]{36}/d/(.*)$"#)
    public static func key(forPath path: String) -> String {
        let range = NSRange(path.startIndex..., in: path)
        if let match = translocation.firstMatch(in: path, range: range), let tail = Range(match.range(at: 1), in: path) {
            return "translocated/" + path[tail]
        }
        return path
    }
}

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
}

public enum CodeRequirementStoreError: Error, Equatable { case invalidRequirement, tooManyRecords, storageFailure, notFound }

/// Stored requirements, in memory and optionally in an encrypted file (same envelope as the settings store). A change
/// is written first and applied in memory only when the write worked, so the file and the memory never disagree.
public actor CodeRequirementStore {
    private struct Document: Codable {
        var schema: Int
        var records: [CodeRequirementRecord]
    }
    public static let format = "OpenConnection.CodeRequirements"
    public static let maximumRecords = 5_000
    /// Size limit to give the `EncryptedSettingsStore` that holds the file.
    public static let maximumFileBytes = 8 * 1024 * 1024
    private var records: [String: CodeRequirementRecord] = [:]
    private let file: EncryptedSettingsStore?
    private var revision: UInt64 = 0

    /// - Parameter file: nil keeps the requirements in memory only (tests); a host passes an `EncryptedSettingsStore`
    ///   created with `format: CodeRequirementStore.format`.
    public init(file: EncryptedSettingsStore? = nil) async throws {
        self.file = file
        if let file, let stored = try await file.load() {
            let document = try ConfigurationWire.decoder.decode(Document.self, from: stored.data)
            guard document.schema == 1 else { throw ServiceError.invalidConfiguration("Stored code requirements are not readable") }
            // A record whose text no longer parses cannot protect anything; dropping it would silently disable the check,
            // so a damaged file stops the load instead.
            for record in document.records {
                guard CodeSignatureChecker.isWellFormedRequirement(record.requirement) else {
                    throw ServiceError.invalidConfiguration("Stored code requirement is malformed")
                }
                records[record.key] = record
            }
            revision = stored.revision
        }
    }

    public func all() -> [CodeRequirementRecord] { records.values.sorted { $0.key < $1.key } }
    public func record(forKey key: String) -> CodeRequirementRecord? { records[key] }
    public var count: Int { records.count }

    /// Stores `record` unless the executable already has one. Returns whether it was stored.
    @discardableResult
    public func insertIfAbsent(_ record: CodeRequirementRecord) async throws -> Bool {
        guard records[record.key] == nil else { return false }
        try await commit { $0[record.key] = record }
        return true
    }
    /// Replaces the requirement of an executable (a person accepted a modification).
    public func replace(_ record: CodeRequirementRecord) async throws { try await commit { $0[record.key] = record } }
    @discardableResult
    public func remove(key: String) async throws -> Bool {
        guard records[key] != nil else { return false }
        try await commit { $0.removeValue(forKey: key) }
        return true
    }

    private func commit(_ change: (inout [String: CodeRequirementRecord]) -> Void) async throws {
        var candidate = records
        change(&candidate)
        guard candidate.count <= Self.maximumRecords else { throw CodeRequirementStoreError.tooManyRecords }
        for record in candidate.values where record.requirement.utf8.count > 16 * 1024 || !CodeSignatureChecker.isWellFormedRequirement(record.requirement) {
            throw CodeRequirementStoreError.invalidRequirement
        }
        if let file {
            do {
                let data = try ConfigurationWire.encoder.encode(Document(schema: 1, records: candidate.values.sorted { $0.key < $1.key }))
                revision = try await file.save(data, expectedRevision: revision == 0 ? nil : revision)
            } catch { throw CodeRequirementStoreError.storageFailure }
        }
        records = candidate
    }

    /// Re-encrypts the file under another key identifier (see `ConfigurationService.recrypt`).
    @discardableResult
    func rekey(to identifier: String) async throws -> Bool {
        guard let file else { return false }
        let next = try await file.rekey(to: identifier, expectedRevision: revision == 0 ? nil : revision)
        if next > 0 { revision = next }
        return next > 0
    }
    func adopt(_ identifier: String) async { await file?.adoptKeyIdentifier(identifier) }
    func rekeyBack(to identifier: String) async {
        if let file, let next = try? await file.rekey(to: identifier, expectedRevision: revision == 0 ? nil : revision) { revision = next }
    }
    var fileRevision: UInt64 { revision }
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
}
public struct CurrentIdentity: Codable, Equatable, Sendable {
    public var identifier: String?
    public var teamIdentifier: String?
    public var cdHash: Data?
    public var signatureKind: SignatureKind
    public var designatedRequirement: String?
    public var validity: DynamicSignatureValidity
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
}
/// Carried by a `Prompt` whose flow was sent to the alert because a stored requirement is not satisfied.
public struct IdentityChange: Codable, Equatable, Sendable {
    public var severity: IdentitySeverity
    public var subjects: [IdentitySubject]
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
}
/// `removeCodeRequirement(payload:)`.
public struct CodeRequirementRemoval: Codable, Sendable {
    public var key: String
    public init(key: String) { self.key = key }
}
