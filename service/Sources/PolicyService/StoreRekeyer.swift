import Foundation
import PolicyCore
import PolicyWire

/// Re-encrypts the service's four stores under a new key, all or nothing (SRP-SVC-03): the configuration, the settings, the
/// service state and the code requirements. Each file is replaced atomically and the old key stays usable until its file is written.
/// If a later step fails, the files already rewritten are rewritten back under the old key, newest first.
struct StoreRekeyer: Sendable {
    /// The revision of each file, as the service holds it. Updated as files are rewritten, and on a failure to what is on disk
    /// after the rollback, so the service keeps step with its files either way.
    struct Revisions {
        var configuration: UInt64
        var settings: UInt64
        var state: UInt64
    }
    let configurationStore: EncryptedConfigurationStore
    let settingsStore: EncryptedSettingsStore?
    let stateStore: EncryptedSettingsStore?
    let codeRequirements: CodeRequirementStore?

    /// A new key identifier must be different from the old one, non-empty, at most 128 bytes and free of control characters.
    static func validate(_ new: String, replacing old: String) throws {
        guard !new.isEmpty, new.utf8.count <= 128, !new.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }), new != old else {
            throw ServiceError.invalidConfiguration("A different, valid key identifier is required")
        }
    }

    /// Rewrites every store under `new`, then calls `handler` (the host records the new identifier). Returns the names of the
    /// stores rewritten. On any failure, everything rewritten is rolled back to `old` and a service error is thrown.
    func rekey(
        _ configuration: Configuration, from old: String, to new: String, revisions: inout Revisions,
        handler: (@Sendable (String) async throws -> Void)?
    ) async throws -> [String] {
        var rewritten: [String] = []
        let saved = revisions
        do {
            revisions.configuration = try await configurationStore.save(configuration, keyIdentifier: new, expectedRevision: saved.configuration)
            rewritten.append("configuration")
            if let settingsStore {
                let value = try await settingsStore.rekey(to: new, expectedRevision: revisions.settings == 0 ? nil : revisions.settings)
                if value > 0 {
                    revisions.settings = value
                    rewritten.append("settings")
                }
            }
            if let stateStore {
                let value = try await stateStore.rekey(to: new, expectedRevision: revisions.state == 0 ? nil : revisions.state)
                if value > 0 {
                    revisions.state = value
                    rewritten.append("state")
                }
            }
            if let codeRequirements { if try await codeRequirements.rekey(to: new) { rewritten.append("codeRequirements") } }
            if let handler { try await handler(new) }
        } catch {
            await rollBack(rewritten, configuration, to: old, revisions: &revisions, saved: saved)
            Log.error(.config, "Re-encryption failed and was rolled back", detail: "\(error)")
            throw Self.serviceError(error)
        }
        return rewritten
    }

    /// Best effort: a store that cannot be rewritten back still opens with the new key.
    private func rollBack(_ rewritten: [String], _ configuration: Configuration, to old: String, revisions: inout Revisions, saved: Revisions) async {
        if rewritten.contains("codeRequirements"), let codeRequirements { await codeRequirements.rekeyBack(to: old) }
        if rewritten.contains("state"), let stateStore,
            let value = try? await stateStore.rekey(to: old, expectedRevision: revisions.state == 0 ? nil : revisions.state)
        {
            revisions.state = value > 0 ? value : saved.state
        }
        if rewritten.contains("settings"), let settingsStore,
            let value = try? await settingsStore.rekey(to: old, expectedRevision: revisions.settings == 0 ? nil : revisions.settings)
        {
            revisions.settings = value > 0 ? value : saved.settings
        }
        if rewritten.contains("configuration") {
            let value = try? await configurationStore.save(configuration, keyIdentifier: old, expectedRevision: revisions.configuration)
            revisions.configuration = value ?? saved.configuration
        }
    }

    /// The store identifies the new key from now on.
    func adopt(_ new: String) async {
        await settingsStore?.adoptKeyIdentifier(new)
        await stateStore?.adoptKeyIdentifier(new)
        await codeRequirements?.adopt(new)
    }

    private static func serviceError(_ error: any Error) -> any Error {
        if let reply = error as? ServiceReplyError { return reply }
        if let known = error as? ConfigurationStoreError {
            if case .revisionConflict(_, let actual) = known { return ServiceError.revisionConflict(current: actual ?? 0) }
            if known == .invalidKey { return ServiceError.invalidConfiguration("Unknown or unusable key") }
        }
        return ServiceError.storageFailure
    }
}
