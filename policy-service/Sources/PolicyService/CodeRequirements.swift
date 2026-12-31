import Foundation
import PolicyCore
import ProcessIdentityBoundary
import PolicyWire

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

public enum CodeRequirementStoreError: Error, Equatable { case invalidRequirement, tooManyRecords, storageFailure, notFound }

/// Stored requirements, in memory and optionally in an encrypted file (same envelope as the settings store). A change
/// is written first and applied in memory only when the write worked, so the file and the memory never disagree.
public actor CodeRequirementStore {
    private struct Document: Codable {
        /// The only schema this build reads and writes.
        static let schemaVersion = 1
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
    /// Changes are made one after the other: writing the file lets others begin, and they would start from a revision that is about to pass.
    private var isChanging = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    /// - Parameter file: nil keeps the requirements in memory only (tests); a host passes an `EncryptedSettingsStore`
    ///   created with `format: CodeRequirementStore.format`.
    public init(file: EncryptedSettingsStore? = nil) async throws {
        self.file = file
        if let file, let stored = try await file.loadOrRestore() {
            let document = try WireCoding.decoder.decode(Document.self, from: stored.data)
            guard document.schema == Document.schemaVersion else { throw ServiceError.invalidConfiguration("Stored code requirements are not readable") }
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
        try await commit {
            guard $0[record.key] == nil else { return false }
            $0[record.key] = record
            return true
        }
    }
    /// Replaces the requirement of an executable (a person accepted a modification).
    public func replace(_ record: CodeRequirementRecord) async throws {
        try await commit {
            $0[record.key] = record
            return true
        }
    }
    @discardableResult
    public func remove(key: String) async throws -> Bool {
        try await commit { $0.removeValue(forKey: key) != nil }
    }

    private func acquire() async {
        if isChanging { await withCheckedContinuation { waiting.append($0) } } else { isChanging = true }
    }
    private func release() {
        if waiting.isEmpty { isChanging = false } else { waiting.removeFirst().resume() }
    }
    /// Saves what `change` makes of the records, unless it answers that there is nothing to change. Returns its answer.
    @discardableResult
    private func commit(_ change: (inout [String: CodeRequirementRecord]) -> Bool) async throws -> Bool {
        await acquire()
        defer { release() }
        var candidate = records
        guard change(&candidate) else { return false }
        guard candidate.count <= Self.maximumRecords else { throw CodeRequirementStoreError.tooManyRecords }
        for record in candidate.values where record.requirement.utf8.count > 16 * 1024 || !CodeSignatureChecker.isWellFormedRequirement(record.requirement) {
            throw CodeRequirementStoreError.invalidRequirement
        }
        if let file {
            do {
                let data = try WireCoding.encoder.encode(Document(schema: Document.schemaVersion, records: candidate.values.sorted { $0.key < $1.key }))
                revision = try await file.save(data, expectedRevision: revision == 0 ? nil : revision)
            } catch { throw CodeRequirementStoreError.storageFailure }
        }
        records = candidate
        return true
    }

    /// Re-encrypts the file under another key identifier (see `ConfigurationService.recrypt`).
    @discardableResult
    func rekey(to identifier: String) async throws -> Bool {
        guard let file else { return false }
        await acquire()
        defer { release() }
        let next = try await file.rekey(to: identifier, expectedRevision: revision == 0 ? nil : revision)
        if next > 0 { revision = next }
        return next > 0
    }
    func adopt(_ identifier: String) async { await file?.adoptKeyIdentifier(identifier) }
}
