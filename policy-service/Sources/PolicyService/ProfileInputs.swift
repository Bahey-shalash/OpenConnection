import Foundation
import PolicyCore
import PolicyWire

/// What may choose the active profile, each kept on its own: a choice by hand, the Focus of each person, the network, and the profile the
/// service started with. The profile in force is worked out from them every time. Nothing remembers what was active before, so when one of
/// them ends, what the others say now applies.
struct ProfileInputs: Codable, Equatable {
    /// What one of them says. nil is a choice too: no profile.
    struct Choice: Codable, Equatable {
        var profileID: String?
    }
    /// The Focus of one person. It stays, empty, after the Focus ended: its time tells a change that arrives late.
    struct PersonFocus: Codable, Equatable {
        var userID: UInt32
        var choice: FocusChoice
        /// Seconds since 1970, as in `FocusChange`.
        var changedAt: TimeInterval
        /// An administrator answers for macOS's own services, so theirs are the questions held as well.
        var isAdministrator: Bool
    }

    /// Stands until the network decides something else, or until it is taken back.
    private(set) var byHand: Choice?
    private(set) var network: Choice?
    /// The network the last decision was made for, so that the same one after a pause is no new decision.
    private var decidedNetwork: NetworkSnapshot?
    private var startup: Choice?
    private(set) var focus: [PersonFocus] = []

    init(startup profileID: String?) { startup = Choice(profileID: profileID) }

    // MARK: what is in force

    /// The profile of the Mac: of macOS's own services, of the DNS proxy, and of everybody unless a Focus of their own says otherwise. Services
    /// work for whoever uses the Mac, so they follow the Focus that changed last.
    var forTheMac: (profileID: String?, source: ActiveProfileSource?) {
        effective(focus: focus.filter { $0.choice.profileID != nil }.max { $0.changedAt < $1.changedAt })
    }
    /// The profile for the programs of one person. A Focus is that person's alone.
    func effective(for userID: UInt32) -> (profileID: String?, source: ActiveProfileSource?) {
        SystemAccounts.contains(userID) ? forTheMac : effective(focus: focus(of: userID))
    }
    /// The profile without anybody's Focus.
    var withoutFocus: String? { effective(focus: nil).profileID }

    /// A choice by hand goes first, then the Focus, then the network. `source` is nil for the profile of the start.
    private func effective(focus: PersonFocus?) -> (profileID: String?, source: ActiveProfileSource?) {
        if let byHand { return (byHand.profileID, .manual) }
        if let profileID = focus?.choice.profileID { return (profileID, .focus) }
        if let network { return (network.profileID, .automatic) }
        return (startup?.profileID, nil)
    }

    /// Which profile holds for whom, for the coordinator.
    var assignment: ProfileAssignment {
        ProfileAssignment(
            mac: forTheMac.profileID, people: Dictionary(focus.map { ($0.userID, effective(for: $0.userID).profileID) }, uniquingKeysWith: { $1 }),
            everyoneElse: withoutFocus)
    }

    /// Whose questions wait for the end of a Focus, and whether that person is an administrator.
    var questionHolders: [UInt32: Bool] {
        Dictionary(focus.filter(\.choice.holdsQuestions).map { ($0.userID, $0.isAdministrator) }, uniquingKeysWith: { $1 })
    }

    // MARK: changes

    /// A person chose `profileID`. No profile, while nothing else would bring one either, is no choice that has to stand against a later one.
    mutating func choose(_ profileID: String?) {
        byHand = nil
        if profileID != nil || forTheMac.profileID != nil || focus.contains(where: { $0.choice.profileID != nil }) { byHand = Choice(profileID: profileID) }
        // Chosen while the router is looked for: it holds for the network being joined, not for the one whose router was known before.
        if decidedNetwork?.isSettling == true { decidedNetwork?.routerHardwareAddress = nil }
    }
    /// The person takes the choice back.
    mutating func release() { byHand = nil }

    /// The network's decision. A choice by hand ends when the network is another one, when it now decides something else, or when `isNew`:
    /// the person just changed how networks choose.
    mutating func decide(_ profileID: String?, for snapshot: NetworkSnapshot, isNew: Bool) {
        var place = Self.place(of: snapshot)
        var last = decidedNetwork.map(Self.place)
        // Until the router is found or the search for it is over, it may be the one from before. One found later is no other network either.
        if place.routerHardwareAddress == nil, place.isSettling == true {
            place.routerHardwareAddress = last?.routerHardwareAddress
        } else if last?.routerHardwareAddress == nil {
            last?.routerHardwareAddress = place.routerHardwareAddress
        }
        last?.isSettling = place.isSettling
        let decision = Choice(profileID: profileID)
        if isNew || decision != network || place != last { byHand = nil }
        network = decision
        decidedNetwork = place
    }

    /// `snapshot` without what does not tell its network from another one: the time, and a VPN, which runs over it.
    private static func place(of snapshot: NetworkSnapshot) -> NetworkSnapshot {
        var place = snapshot
        place.observedAt = Date(timeIntervalSince1970: 0)
        place.vpnRemoteHostname = nil
        place.vpns = nil
        return place
    }

    func focus(of userID: UInt32) -> PersonFocus? { focus.first { $0.userID == userID } }
    /// Takes the Focus of a person unless it is no newer than the last one taken. A time still to come, from before the clock was set back, does
    /// not keep later changes out.
    /// - Returns: whether it was taken.
    mutating func take(_ new: PersonFocus, now: TimeInterval) -> Bool {
        if let last = focus(of: new.userID), last.changedAt <= now, new.changedAt <= last.changedAt { return false }
        focus.removeAll { $0.userID == new.userID }
        focus.append(new)
        return true
    }

    /// Forgets choices of profiles that are gone.
    mutating func keep(only profiles: [Profile]) {
        let known = Set(profiles.map(\.id))
        func isGone(_ choice: Choice?) -> Bool { choice?.profileID.map { !known.contains($0) } ?? false }
        if isGone(byHand) { byHand = nil }
        if isGone(network) { network = nil }
        if isGone(startup) { startup = nil }
        for index in focus.indices where focus[index].choice.profileID.map({ !known.contains($0) }) == true { focus[index].choice.profileID = nil }
    }
}

/// Which profile holds for whom.
struct ProfileAssignment: Equatable, Sendable {
    /// macOS's own services, and whoever has none of their own below.
    var mac: String?
    /// The people whose Focus the service was told about.
    var people: [UInt32: String?] = [:]
    /// Every other person.
    var everyoneElse: String?

    /// The profile for a flow of `userID`; nil, an unknown owner, is the Mac's.
    func profile(for userID: UInt32?) -> String? {
        guard let userID, !SystemAccounts.contains(userID) else { return mac }
        return people[userID] ?? everyoneElse
    }
    /// Whether one profile holds for everybody, as without a Focus.
    var isUniform: Bool { everyoneElse == mac && people.values.allSatisfy { $0 == mac } }
}

extension ProfileInputs {
    /// The inputs of a state file from before they were kept apart: what was chosen by hand and by the network still is.
    init(migrating state: ServiceState) {
        switch state.source {
        case .manual:
            self.init(startup: nil)
            choose(state.activeProfileID)
        case .automatic:
            self.init(startup: nil)
            network = Choice(profileID: state.activeProfileID)
        case .startup, .restored, .focus: self.init(startup: state.activeProfileID)
        }
    }
}
