import Foundation
import Observation
import PolicyCore
import PolicyWire

/// Follows what the service reports about the network: asks about one nobody has decided on yet, and says when a network changed the profile.
/// The service alone switches, so that works without the app. This only reacts to reports that arrive anyway and starts nothing by itself.
@MainActor @Observable public final class NetworkFollower {
    private let store: RuleStore
    private let profiles: ProfileController
    private let notifier: any UserNotifying
    /// The network this Mac is in, when it is not to be asked about again before the next join.
    var decidedLater: NetworkMatch?
    /// When the last switch the app knows of happened; nil until the first report, whose switch is no news.
    @ObservationIgnored private var lastSwitch: Date?

    init(store: RuleStore, profiles: ProfileController, notifier: any UserNotifying) {
        self.store = store
        self.profiles = profiles
        self.notifier = notifier
    }

    // MARK: the question

    /// The network to ask about, or nil. Worked out from the last report and the settings, so it goes by itself when either changes. While the
    /// service still finds out which router the network has, it waits: a moment later the network may turn out to be a known one.
    public var question: NetworkSnapshot? {
        let settings = store.settings.profiles
        guard settings.automaticSwitching, let status = store.mirror.status.networkStatus, let network = status.snapshot, let stay = network.stay,
            network.isSettling != true, decidedLater.map({ !stay.isSameStay(as: $0) }) ?? true,
            (settings.unknownNetwork == .ask && status.outcome == .noMatch) || mayBeKnown(network)
        else { return nil }
        // The service looks at an answer at the next join, so until then the last report does not know of it.
        let isDecided = settings.rememberedNetworks.action(for: network.context) != nil || store.configuration.automaticProfile(for: network.context) != nil
        return isDecided ? nil : network
    }
    /// Whether an entry from before routers were told apart may mean this network (`NetworkMatch.mayMean`). It is asked about whatever the setting
    /// for unknown networks says, because the entry no longer works by itself and the person's choice would be lost without a word.
    private func mayBeKnown(_ network: NetworkSnapshot) -> Bool {
        let context = network.context
        return store.settings.profiles.rememberedNetworks.mayMean(context)
            || store.profiles.contains { $0.networks.contains { $0.mayMean(context) } }
    }
    var questionText: String { SettingsText.networkQuestion(remembers: remembersAnswer, mayBeKnown: question.map(mayBeKnown) ?? false) }
    /// Whether this Mac will know the network again.
    var remembersAnswer: Bool { question?.identity != NetworkMatch() }

    /// Closes the question without an answer. It comes back at the next join.
    public func decideLater() { decidedLater = question?.stay }
    /// Turns a profile on, now and at each join.
    public func turnOn(profileID: String) throws {
        guard let network = question, let identity = network.identity else { return }
        // Linked first: with rule editing locked that is refused, and then the profile must not have been turned on.
        if remembersAnswer {
            guard store.settings.security.allowProfileSwitching else { throw ProfileError.switchingNotAllowed }
            try profiles.addNetwork(identity, to: profileID, confirming: network.context)
        }
        try profiles.activate(profileID)
        if !remembersAnswer { decideLater() }
    }
    /// Turns the active profile off, now and at each join.
    public func turnProfileOff() throws {
        guard question != nil else { return }
        try profiles.activate(nil)
        remember(.deactivate)
    }
    /// Leaves the profile alone, now and at each join.
    public func doNothing() { remember(.nothing) }
    private func remember(_ action: UnknownNetworkSetting) {
        guard let network = question, let identity = network.identity else { return }
        if remembersAnswer {
            store.settings.profiles.rememberedNetworks.remember(action, on: identity, confirming: network.context)
        } else {
            decideLater()
        }
    }

    // MARK: the reports

    func follow(_ status: NetworkStatus) {
        if let left = decidedLater { decidedLater = status.snapshot?.stay.flatMap { $0.isSameStay(as: left) ? $0 : nil } }
        let switchedAt = status.switchedAt ?? .distantPast
        // One dated after now was made before the clock was set back, and one dated before now that is reported now came later.
        let last = lastSwitch.flatMap { $0 > store.now && status.switchedAt != nil && switchedAt <= store.now ? .distantPast : $0 }
        defer { lastSwitch = max(switchedAt, last ?? .distantPast) }
        guard let last, switchedAt > last, store.settings.notifications.profileSwitching else { return }
        let wanted =
            switch status.outcome {
            case .switched, .unchanged, .unknownNetworkProfile: status.matchedProfileID
            // The network changed once more before this was read, so the report no longer names the profile.
            case .noMatch, .disabled, .offline, nil: store.activeProfileID
            }
        guard let wanted else { return notifier.post(kind: .profileSwitch, title: tr("Profile changed"), body: tr("The profile was turned off.")) }
        guard let name = store.profiles.first(where: { $0.id == wanted })?.name else { return }
        notifier.post(kind: .profileSwitch, title: tr("Profile changed"), body: tr("Profile %@ is active.", name))
    }
}

extension NetworkSnapshot {
    /// What tells this network from others, as a profile or an answer remembers it. Empty when nothing does, nil while there is no usable network.
    /// A router's address without its hardware address does not, because many networks use the same one, and neither do the interface, which
    /// they all share, or a VPN: what is remembered would hold in a network nobody decided on.
    var identity: NetworkMatch? {
        guard satisfied else { return nil }
        let network = context
        guard network.wifiSSID != nil || (network.networkFingerprint != nil && network.routerHardwareAddress != nil) else { return NetworkMatch() }
        return NetworkMatch(
            networkFingerprint: network.networkFingerprint, routerHardwareAddress: network.networkFingerprint == nil ? nil : network.routerHardwareAddress,
            wifiSSID: network.wifiSSID, vpnRemoteHostname: vpns?.first?.label ?? network.vpnRemoteHostname)
    }
    /// The network this Mac is in, for as long as it stays there: all that is known about it, also what would not tell it from others later. A
    /// VPN that comes or goes does not end the stay.
    var stay: NetworkMatch? {
        guard satisfied else { return nil }
        let network = context
        return NetworkMatch(
            interfaceName: network.interfaceName, networkFingerprint: network.networkFingerprint, routerHardwareAddress: network.routerHardwareAddress,
            wifiSSID: network.wifiSSID)
    }
}

extension NetworkMatch {
    /// The hardware address may become known during the stay.
    fileprivate func isSameStay(as other: NetworkMatch) -> Bool {
        var other = other
        if routerHardwareAddress == nil || other.routerHardwareAddress == nil { other.routerHardwareAddress = routerHardwareAddress }
        return self == other
    }
}
