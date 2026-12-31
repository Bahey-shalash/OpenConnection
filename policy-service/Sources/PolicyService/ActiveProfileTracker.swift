import Foundation
import PolicyCore
import PolicyWire

/// What chooses the active profile (`ProfileInputs`) and the last network, and their encrypted state file (SRP-SVC-03). It restores them at
/// start, records each change with its time, and decides what a network change means under the switching settings. Owned by
/// `ConfigurationService`, which calls it with its lock held and applies a switch to the coordinator; never shared.
final class ActiveProfileTracker {
    /// What a network change asks for: the status to record and, when switching applies, the profile to activate (nil turns it off).
    struct NetworkPlan {
        var status: NetworkStatus
        var target: (id: String?, outcome: NetworkSwitchOutcome)?
    }
    /// nil when the host keeps no state file: every save then counts as done.
    let store: EncryptedSettingsStore?
    private(set) var state = ServiceState()
    private(set) var inputs: ProfileInputs
    private(set) var revision: UInt64 = 0
    /// True after a save failed, until one succeeds (`ActiveProfileState.persisted`).
    private(set) var dirty = false
    /// The clean-up of ended rules that is not in the configuration file yet: its boot, and the revision of the file without it.
    private var unsavedCleanup: (bootID: String, revision: UInt64)?

    init(store: EncryptedSettingsStore?, activeProfileID: String?) {
        self.store = store
        inputs = ProfileInputs(startup: activeProfileID)
        state.activeProfileID = activeProfileID
    }

    /// The profile of the Mac (`ProfileInputs.forTheMac`).
    var activeProfileID: String? { inputs.forTheMac.profileID }
    var network: NetworkStatus { state.network ?? NetworkStatus() }
    /// The profile of the caller, or of the Mac without one. A profile read back after a restart says so until something changes it.
    func profileState(for userID: UInt32?) -> ActiveProfileState {
        let effective = userID.map(inputs.effective(for:)) ?? inputs.forTheMac
        let isRestored = state.source == .restored && effective.source != .focus
        return ActiveProfileState(
            profileID: effective.profileID, source: isRestored ? .restored : effective.source ?? state.source, changedAt: state.changedAt, persisted: !dirty,
            chosenByHand: inputs.byHand == nil ? nil : true)
    }

    /// Restores the saved state. A profile deleted since the state was written cannot be restored, and the start-up profile is
    /// dropped too, as the saved state is the newer word.
    nonisolated(nonsending) func load(knownProfiles profiles: [Profile]) async throws {
        guard let store, let stored = try await store.loadOrRestore() else { return }
        guard let saved = try? WireCoding.decoder.decode(ServiceState.self, from: stored.data), saved.schema == ServiceState.schemaVersion else {
            throw ServiceError.invalidConfiguration("Stored service state is not readable")
        }
        revision = stored.revision
        state = saved
        inputs = saved.inputs ?? ProfileInputs(migrating: saved)
        inputs.keep(only: profiles)
        state.activeProfileID = inputs.withoutFocus
        state.source = state.activeProfileID == saved.activeProfileID ? .restored : .startup
    }

    /// Takes the new inputs and writes the state. `source` is what changed the profile without a Focus, nil when a Focus changed.
    nonisolated(nonsending) func record(_ new: ProfileInputs, source: ActiveProfileSource?, at time: Date) async {
        if new.assignment != inputs.assignment { state.changedAt = time }
        inputs = new
        state.activeProfileID = new.withoutFocus
        if let source { state.source = source }
        _ = await persist()
    }
    /// Takes inputs that change no profile, for the next save.
    func update(_ new: ProfileInputs) { inputs = new }
    /// Whether ended rules were already cleaned up in this boot. A clean-up that could not be saved counts too: the rules of the last boot are
    /// gone from memory, and what looks like one of them now was made since.
    func hasCleanedUp(in bootID: String) -> Bool { state.bootID == bootID || unsavedCleanup?.bootID == bootID }
    /// Ended rules leave memory in `bootID`; the configuration file at `revision` still holds them.
    func beginCleanup(in bootID: String, revision: UInt64) { unsavedCleanup = (bootID, revision) }
    /// Writes down that `bootID` is cleaned up, unless the configuration file, at `revision`, still holds rules that ended: then the next start
    /// has to delete them again. Every save writes the whole configuration, so any later one deleted them from the file.
    nonisolated(nonsending) func recordCleanup(in bootID: String, revision: UInt64) async {
        guard unsavedCleanup?.revision != revision else { return }
        unsavedCleanup = nil
        guard state.bootID != bootID else { return }
        state.bootID = bootID
        _ = await persist()
    }
    /// For the next save: the login sessions of the last boot are over.
    func forgetSessionRules() { state.sessionRules = nil }
    /// Writes down the rules `LoginSessionRules` has to know after a restart of the service.
    nonisolated(nonsending) func record(sessionRules rules: [String: String]) async {
        guard rules != state.sessionRules ?? [:] else { return }
        state.sessionRules = rules.isEmpty ? nil : rules
        _ = await persist()
    }
    func setNetwork(_ status: NetworkStatus) { state.network = status }
    /// Writes the state. A failure is remembered (`dirty`) and reported as not persisted; it is not an error of the change.
    @discardableResult
    nonisolated(nonsending) func persist() async -> Bool {
        guard let store else {
            dirty = false
            return true
        }
        do {
            state.inputs = inputs
            let data = try WireCoding.encoder.encode(state)
            revision = try await store.save(data, expectedRevision: revision == 0 ? nil : revision)
            dirty = false
            return true
        } catch {
            // Said once: the state is written at every network change, and a full disk would repeat it for hours.
            if !dirty { Log.error(.config, "The active profile and network could not be saved", detail: "\(error)") }
            dirty = true
            return false
        }
    }
    /// The revision of the file after `StoreRekeyer` rewrote it.
    func adopt(revision: UInt64) { self.revision = revision }

    /// What `snapshot` means. Offline and switching off record the network only. Otherwise the profile
    /// `Configuration.automaticProfile(for:)` picks (our clone-specific selection: priority, then most specific match, then ID), or
    /// for an unmatched network what the person answered for it, or else the unknown-network setting, says what happens.
    func plan(for snapshot: NetworkSnapshot, configuration: Configuration, settings: ServiceSettings) -> NetworkPlan {
        var plan = NetworkPlan(status: NetworkStatus(snapshot: snapshot, matchedProfileID: nil, outcome: nil, switchedAt: state.network?.switchedAt))
        if !snapshot.satisfied {
            plan.status.outcome = .offline
        } else if !settings.automaticProfileSwitching {
            plan.status.outcome = .disabled
        } else if let profile = configuration.automaticProfile(for: snapshot.context) {
            plan.status.matchedProfileID = profile.id
            plan.target = (profile.id, .switched)
        } else {
            switch settings.rememberedNetworks.action(for: snapshot.context) ?? settings.unknownNetwork {
            case .deactivate: plan.target = (nil, .unknownNetworkProfile)
            case .activate:
                if let id = settings.unknownNetworkProfileID, configuration.profiles.contains(where: { $0.id == id }) {
                    plan.status.matchedProfileID = id
                    plan.target = (id, .unknownNetworkProfile)
                } else {
                    plan.status.outcome = .noMatch
                }
            case .ask, .nothing, .unknown: plan.status.outcome = .noMatch
            }
        }
        return plan
    }
}
