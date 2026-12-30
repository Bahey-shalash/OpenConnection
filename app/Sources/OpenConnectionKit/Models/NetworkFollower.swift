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

    /// The network to ask about, or nil. Worked out from the last report and the settings, so it goes by itself when either changes.
    public var question: NetworkSnapshot? {
        let settings = store.settings.profiles
        guard settings.automaticSwitching, settings.unknownNetwork == .ask, let status = store.mirror.status.networkStatus, status.outcome == .noMatch,
            let network = status.snapshot, let identity = network.identity, identity != decidedLater
        else { return nil }
        // The service looks at an answer at the next join, so until then the last report does not know of it.
        let isDecided = settings.rememberedNetworks.action(for: network.context) != nil || store.configuration.automaticProfile(for: network.context) != nil
        return isDecided ? nil : network
    }
    /// Whether this Mac will know the network again.
    var remembersAnswer: Bool { question?.identity != NetworkMatch() }

    /// Closes the question without an answer. It comes back at the next join.
    public func decideLater() { decidedLater = question?.identity }
    /// Turns a profile on, now and at each join.
    public func turnOn(profileID: String) throws {
        guard let network = question?.identity else { return }
        try profiles.activate(profileID)
        if remembersAnswer { try profiles.addNetwork(network, to: profileID) } else { decideLater() }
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
        guard let network = question?.identity else { return }
        if remembersAnswer { store.settings.profiles.rememberedNetworks.remember(action, on: network) } else { decideLater() }
    }

    // MARK: the reports

    func follow(_ status: NetworkStatus) {
        if decidedLater != nil, status.snapshot?.identity != decidedLater { decidedLater = nil }
        let switchedAt = status.switchedAt ?? .distantPast
        defer { lastSwitch = max(switchedAt, lastSwitch ?? .distantPast) }
        guard let lastSwitch, switchedAt > lastSwitch, store.settings.notifications.profileSwitching else { return }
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
    /// What tells this network from others, as a profile or an answer remembers it. Empty when macOS reports nothing about it, nil while there
    /// is no usable network. The interface counts only without anything better, because many networks share it.
    var identity: NetworkMatch? {
        guard satisfied else { return nil }
        let network = context
        return NetworkMatch(
            interfaceName: network.networkFingerprint == nil && network.wifiSSID == nil ? network.interfaceName : nil,
            networkFingerprint: network.networkFingerprint, wifiSSID: network.wifiSSID, vpnRemoteHostname: network.vpnRemoteHostname)
    }
}
