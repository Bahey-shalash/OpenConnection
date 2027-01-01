import Foundation
import PolicyCore
import PolicyWire

/// What chooses the active profile: a person by hand, the Focus of each person, and the network. Each call changes one of the `ProfileInputs` and
/// puts in force what follows from all of them.
extension ConfigurationService {
    /// A person's choice, kept across restarts; nil is no profile. It goes before the Focus and the network until the network decides something
    /// else or the choice is taken back (`releaseActiveProfile`).
    @discardableResult
    public func setActiveProfile(_ id: String?, as actor: ConfigurationActor) async throws -> ActiveProfileState {
        await acquire()
        defer { release() }
        try authorizer.authorize(.setActiveProfile, as: actor)
        if let id, !configuration.profiles.contains(where: { $0.id == id }) { throw ServiceError.invalidConfiguration("Unknown profile") }
        var inputs = profiles.inputs
        inputs.choose(id)
        try authorizer.authorizeEffect(from: (configuration, profiles.inputs), to: (configuration, inputs), as: actor)
        return try await take(inputs, source: .manual, for: actor)
    }
    /// Takes the choice by hand back: what the Focus and the network say now applies.
    @discardableResult
    func releaseActiveProfile(as actor: ConfigurationActor) async throws -> ActiveProfileState {
        await acquire()
        defer { release() }
        try authorizer.authorize(.setActiveProfile, as: actor)
        var inputs = profiles.inputs
        inputs.release()
        try authorizer.authorizeEffect(from: (configuration, profiles.inputs), to: (configuration, inputs), as: actor)
        return try await take(inputs, source: inputs.hasNetworkDecision ? .automatic : .startup, for: actor)
    }
    /// Records changed inputs and puts what follows from them in force. The caller holds the turn (`acquire`).
    private func take(_ inputs: ProfileInputs, source: ActiveProfileSource?, for actor: ConfigurationActor) async throws -> ActiveProfileState {
        let assignment = profiles.inputs.assignment
        if inputs != profiles.inputs {
            // The rules are worked out first: a profile they cannot be worked out for changes nothing.
            let projected = inputs.assignment == assignment ? nil : try project(configuration, inputs.forTheMac.profileID)
            await profiles.record(inputs, source: source, at: coordinator.currentTime)
            if let projected { try await enforce(projected) }
            changes?.publish(.activeProfile)
        } else if profiles.dirty {
            await profiles.persist()
        }
        return profiles.profileState(for: actor.userID)
    }

    /// Called by network discovery whenever the network changes. Records the observation, and, when automatic switching is
    /// on and the network is usable, activates the profile `ActiveProfileTracker.plan` picks for it, or turns the active one off. An
    /// unmatched network follows the answer for it, or else the unknown-network setting. Everything is saved to the encrypted state and announced.
    @discardableResult
    public func networkChanged(_ snapshot: NetworkSnapshot) async throws -> NetworkStatus {
        await acquire()
        defer { release() }
        return try await evaluateNetwork(snapshot)
    }
    /// Called with the lock held.
    /// - Parameter isNew: the person just changed how networks choose, so a choice by hand ends even on the same network.
    func evaluateNetwork(_ snapshot: NetworkSnapshot, isNew: Bool = false) async throws -> NetworkStatus {
        let settings = enforced.settings
        var plan = profiles.plan(for: snapshot, configuration: configuration, settings: settings)
        var inputs = profiles.inputs
        if !snapshot.satisfied {
            inputs.leaveNetwork()
        } else if let target = plan.target {
            inputs.decide(target.id, for: snapshot, isNew: isNew)
        } else if settings.automaticProfileSwitching {
            inputs.decideNothing(for: snapshot)
        }
        if inputs.assignment == profiles.inputs.assignment {
            if plan.target != nil { plan.status.outcome = .unchanged }
            profiles.update(inputs)
            profiles.setNetwork(plan.status)
            await profiles.persist()
            changes?.publish(.network)
            return plan.status
        }
        let projected = try project(configuration, inputs.forTheMac.profileID)
        let now = coordinator.currentTime
        // Behind a Focus the network's choice only waits, or counts for the other people of this Mac: that is no switch to tell about.
        let isSwitch = inputs.forTheMac.profileID != profiles.activeProfileID
        if let target = plan.target { plan.status.outcome = isSwitch ? target.outcome : .unchanged }
        if isSwitch { plan.status.switchedAt = now }
        profiles.setNetwork(plan.status)
        await profiles.record(inputs, source: .automatic, at: now)
        try await enforce(projected)
        changes?.publish([.network, .activeProfile])
        return plan.status
    }

    // MARK: Focus

    /// What the caller's user picked for the Focus that is on now. The same change again, and one that arrives late, changes nothing. A profile
    /// needs what `setActiveProfile` needs; without it, or when it is gone, only the rest is taken.
    func setFocus(_ change: FocusChange, as actor: ConfigurationActor) async throws -> FocusStatus {
        await acquire()
        defer { release() }
        try authorizer.authorize(.setFocus, as: actor)
        guard let userID = actor.userID, change.at.isFinite else { throw ServiceError.invalidConfiguration("Not a Focus change") }
        let now = coordinator.currentTime.timeIntervalSince1970
        var choice = change.choice
        if let id = choice.profileID, !configuration.profiles.contains(where: { $0.id == id }) || !mayChooseProfile(actor) { choice.profileID = nil }
        let last = profiles.inputs.focus(of: userID)
        var inputs = profiles.inputs
        let new = ProfileInputs.PersonFocus(userID: userID, choice: choice, changedAt: min(change.at, now), isAdministrator: actor.isAdministrator)
        if inputs.take(new, now: now) {
            if choice == last?.choice ?? FocusChoice(), new.isAdministrator == last?.isAdministrator ?? new.isAdministrator {
                // Only its time is new. It goes to the disk with the next save.
                profiles.update(inputs)
            } else {
                _ = try await take(inputs, source: nil, for: actor)
                await coordinator.setQuestionHolders(inputs.questionHolders)
                Log.notice(
                    .config, "Focus changed: \(choice.profileID == nil ? "no profile" : "a profile"), questions \(choice.holdsQuestions ? "held" : "asked")")
            }
        }
        return await focusStatus(of: userID)
    }
    /// Who is logged in now, from macOS. The Focus of anyone else ends for macOS's own services, and comes back with that person.
    public func loginsChanged(_ people: Set<UInt32>?) async {
        await acquire()
        defer { release() }
        var inputs = profiles.inputs
        inputs.loggedIn = people
        if inputs.assignment == profiles.inputs.assignment {
            profiles.update(inputs)
        } else {
            do { _ = try await take(inputs, source: nil, for: .internal) } catch {
                Log.error(.config, "The profile could not be changed after someone logged in or out", detail: "\(error)")
            }
        }
        await coordinator.setQuestionHolders(profiles.inputs.questionHolders)
    }
    private func mayChooseProfile(_ actor: ConfigurationActor) -> Bool { (try? authorizer.authorize(.setActiveProfile, as: actor)) != nil }
    func focusStatus(of userID: UInt32) async -> FocusStatus {
        let last = profiles.inputs.focus(of: userID)
        return FocusStatus(
            choice: last?.choice ?? FocusChoice(), changedAt: last?.changedAt, heldQuestions: await coordinator.heldQuestionCount(for: userID))
    }
}
