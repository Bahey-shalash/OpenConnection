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
    /// What the last network that was fully known decided. One that decides nothing leaves it as it is.
    private(set) var network: Choice?
    /// What is decided while the router is still looked for. It counts, but may turn out to be about another network than the one joined.
    private var provisional: Choice?
    /// The network of now, or the last one: then it is not `satisfied`. Also one that decided nothing.
    private var decidedNetwork: NetworkSnapshot?
    /// The network the choice by hand is for; not `satisfied` once the Mac left it. nil without a choice, and in a file from before it was kept.
    private var chosenIn: NetworkSnapshot?
    private var startup: Choice?
    private(set) var focus: [PersonFocus] = []
    /// Who has a login session now, also behind another person's after a fast user switch; nil while macOS has not said. Never saved: a
    /// restart ends every login.
    var loggedIn: Set<UInt32>?

    private enum CodingKeys: CodingKey { case byHand, network, provisional, decidedNetwork, chosenIn, startup, focus }

    init(startup profileID: String?) { startup = Choice(profileID: profileID) }

    // MARK: what is in force

    /// The profile of the Mac: of macOS's own services, of the DNS proxy, and of everybody unless a Focus of their own says otherwise. Services
    /// work for whoever uses the Mac, so they follow the Focus that changed last of those who are logged in.
    var forTheMac: (profileID: String?, source: ActiveProfileSource?) {
        effective(focus: focus.filter { $0.choice.profileID != nil && isLoggedIn($0.userID) }.max { $0.changedAt < $1.changedAt })
    }
    private func isLoggedIn(_ userID: UInt32) -> Bool { loggedIn?.contains(userID) ?? true }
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
        if let network = networkInForce { return (network.profileID, .automatic) }
        return (startup?.profileID, nil)
    }

    private var networkInForce: Choice? { provisional ?? network }
    /// Whether a network has decided anything, a profile or none.
    var hasNetworkDecision: Bool { networkInForce != nil }

    /// Which profile holds for whom, for the coordinator.
    var assignment: ProfileAssignment {
        ProfileAssignment(
            mac: forTheMac.profileID, people: Dictionary(focus.map { ($0.userID, effective(for: $0.userID).profileID) }, uniquingKeysWith: { $1 }),
            everyoneElse: withoutFocus)
    }

    /// Whose questions wait for the end of a Focus, and whether those of macOS's own services wait with them: for an administrator who is
    /// logged in, as nobody would see them otherwise.
    var questionHolders: [UInt32: Bool] {
        Dictionary(focus.filter(\.choice.holdsQuestions).map { ($0.userID, $0.isAdministrator && isLoggedIn($0.userID)) }, uniquingKeysWith: { $1 })
    }

    // MARK: changes

    /// A person chose `profileID`. No profile, while nothing else would bring one either, is no choice that has to stand against a later one.
    mutating func choose(_ profileID: String?) {
        release()
        guard profileID != nil || forTheMac.profileID != nil || focus.contains(where: { $0.choice.profileID != nil }) else { return }
        byHand = Choice(profileID: profileID)
        chosenIn = decidedNetwork
    }
    /// The person takes the choice back.
    mutating func release() {
        byHand = nil
        chosenIn = nil
    }

    /// The network's decision. A choice by hand ends when the network is another one, when it now decides something else, or when `isNew`:
    /// the person just changed how networks choose.
    mutating func decide(_ profileID: String?, for snapshot: NetworkSnapshot, isNew: Bool) {
        join(snapshot, decision: Choice(profileID: profileID), isNew: isNew)
    }
    /// The network decides nothing: the profile stays, also one chosen by hand. That choice is then for this network and ends in the next one
    /// that decides, even when it is the one from before.
    mutating func decideNothing(for snapshot: NetworkSnapshot) { join(snapshot, decision: nil, isNew: false) }
    /// The Mac is offline. What it joins next may be another network.
    mutating func leaveNetwork() {
        decidedNetwork?.satisfied = false
        chosenIn?.satisfied = false
    }

    private mutating func join(_ snapshot: NetworkSnapshot, decision: Choice?, isNew: Bool) {
        let place = Self.place(of: snapshot)
        // A VPN can hide the network it runs over, so this says nothing about where the Mac is.
        if decision == nil, place.gateway == nil || place.interfaceKind == .other {
            provisional = nil
            return
        }
        let chosen = chosenIn ?? decidedNetwork
        let looksTheSame = chosen.map { Self.looksTheSame($0, place) } ?? false
        // Chosen while this very network was joined: whatever it turns out to be, the choice is for it.
        let isChosenOnJoining = looksTheSame && chosen.map { Self.isJoining($0) && $0.satisfied } == true
        if Self.isJoining(place) {
            // The router may still turn out to be the one from before, and the decision another one. Only what looks different is another network.
            if decision != nil, isNew || !looksTheSame { release() }
            provisional = decision
            if !isChosenOnJoining { chosenIn?.satisfied = false }
        } else {
            // A router found late is no other network, unless the Mac was away in between.
            let router = chosen?.routerHardwareAddress
            let isSame = looksTheSame && (router == place.routerHardwareAddress || (router == nil && chosen?.satisfied == true))
            // The same router under another address, as when only IPv6 works right after sleep: the profile linked to the address of before is
            // not found, and that says nothing new about the network.
            if isSame, !isNew, router != nil, chosen?.gateway != place.gateway {
                provisional = decision
                return
            }
            if let decision {
                if isNew || !isSame || (!isChosenOnJoining && decision != network) { release() }
                network = decision
            }
            provisional = nil
            if byHand != nil { chosenIn = place }
        }
        decidedNetwork = place
    }

    /// Whether the router of `place` is still looked for.
    private static func isJoining(_ place: NetworkSnapshot) -> Bool { place.routerHardwareAddress == nil && place.isSettling == true }
    /// Whether two places may be one network, going by all but the router's hardware address. The address of the router does not tell them apart
    /// when it is one router, or when one address is IPv4 and the other IPv6, which a router has both of.
    private static func looksTheSame(_ one: NetworkSnapshot, _ other: NetworkSnapshot) -> Bool {
        let isOneRouter = one.routerHardwareAddress != nil && one.routerHardwareAddress == other.routerHardwareAddress
        let isOtherFamily = Set([one, other].compactMap(\.gateway).map { $0.contains(":") }).count == 2
        func rest(_ place: NetworkSnapshot) -> NetworkSnapshot {
            var place = place
            place.routerHardwareAddress = nil
            place.isSettling = nil
            place.satisfied = true
            if isOneRouter || isOtherFamily { place.gateway = nil }
            return place
        }
        return rest(one) == rest(other)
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
        if isGone(byHand) { release() }
        if isGone(network) { network = nil }
        if isGone(provisional) { provisional = nil }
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
