import Foundation
import PolicyCore
import PolicyWire

/// The app's saved settings object and the part of it the service enforces (SRP-SVC-03). It loads the object at start, validates
/// and saves a change, and answers what is in force. Owned by `ConfigurationService`, which calls it with its lock held and pushes
/// what changed to the coordinator; it is never shared, so its async calls run on the service's actor.
final class EnforcedSettingsStore {
    /// nil when the host keeps no settings file: reads answer the defaults and changes are `unavailable`.
    let store: EncryptedSettingsStore?
    private(set) var data = Data("{}".utf8)
    private(set) var revision: UInt64 = 0
    /// The enforced part, as parsed from `data`.
    private(set) var settings = ServiceSettings()

    /// A pause is over whose end could not be saved, so protection is on whatever `settings` says.
    private(set) var isResumed = false
    /// `settings` with the switches as they are in force.
    var inForce: ServiceSettings {
        var settings = settings
        if isResumed { settings.filterEnabled = true }
        return settings
    }

    /// The saved object was damaged and the one before it is in force.
    private(set) var restored = false
    /// The pause that `endPauseIfDue` last saw. Not saved: uptime means nothing after a restart of the Mac.
    var pause: PauseInForce?

    init(store: EncryptedSettingsStore?) { self.store = store }

    var snapshot: SettingsSnapshot { SettingsSnapshot(revision: revision, data: data) }

    /// Reads the saved object. One invalid additional local range costs only itself (BUG-SVC-01); an object that is not JSON
    /// stops the start.
    nonisolated(nonsending) func load() async throws {
        guard let store, let stored = try await store.loadOrRestore() else { return }
        restored = stored.restored
        guard (try? JSONSerialization.jsonObject(with: stored.data)) is [String: Any] else {
            throw ServiceError.invalidConfiguration("Stored settings are not a JSON object")
        }
        data = stored.data
        revision = stored.revision
        var parsed = ServiceSettings(json: stored.data)
        let dropped = parsed.dropInvalidRanges()
        if !dropped.isEmpty {
            Log.error(.config, "Saved settings: \(dropped.count) invalid additional local network range(s) ignored", detail: dropped.joined(separator: ", "))
        }
        settings = parsed
    }

    /// Validates and saves `change`, then puts it in force. Returns the settings that were in force before, so the caller can
    /// push what changed. The caller has checked that a store exists and that the caller may write.
    nonisolated(nonsending) func save(_ change: SettingsChange) async throws -> ServiceSettings {
        guard let store else { throw ServiceReplyError.unavailable }
        guard change.expectedRevision == revision else { throw ServiceError.revisionConflict(current: revision) }
        guard change.data.count <= ConfigurationWire.maximumSettingsBytes,
            (try? JSONSerialization.jsonObject(with: change.data)) is [String: Any]
        else { throw ServiceError.invalidConfiguration("Settings must be a JSON object up to \(ConfigurationWire.maximumSettingsBytes) bytes") }
        let parsed = ServiceSettings(json: change.data)
        try parsed.validateRanges()
        do { revision = try await store.save(change.data, expectedRevision: revision == 0 ? nil : revision) } catch let error as ConfigurationStoreError {
            if case .revisionConflict(_, let actual) = error { throw ServiceError.revisionConflict(current: actual ?? 0) }
            throw ServiceError.storageFailure
        } catch { throw ServiceError.storageFailure }
        data = change.data
        Log.notice(.config, "Settings changed (revision \(revision))")
        let previous = settings
        settings = parsed
        isResumed = false
        return previous
    }
    /// Protection is on again although the saved settings say off. Returns whether that was not so before.
    func resumeUnsaved() -> Bool {
        defer { isResumed = true }
        return !isResumed
    }

    /// The revision of the file after `StoreRekeyer` rewrote it.
    func adopt(revision: UInt64) { self.revision = revision }
}
