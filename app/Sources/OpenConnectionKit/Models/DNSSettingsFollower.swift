import Clocks
import Foundation
import Observation

/// Hands the DNS settings to the running DNS proxy after they changed, whoever changed them: a switch on the page, an undo, a restored backup or the
/// service's copy. The proxy reads what the service holds, so without this a changed setting would show and do nothing.
@MainActor @Observable public final class DNSSettingsFollower {
    /// From a change until the proxy said it runs with it, could not be told, or stayed silent for `patience`.
    public private(set) var isApplying = false
    /// The pause before a change is handed over: an address being typed is a change per key, and the proxy would change over at each one.
    static let pause: TimeInterval = 1
    /// How long a proxy that was told may take to say so. It asks for its settings and reports every two seconds.
    static let patience: TimeInterval = 15
    private static let lookAgain: TimeInterval = 0.5
    private let activation: ActivationModel
    private let clock: any WallClock
    /// Whether the settings are the service's. The proxy reads them there, so a copy kept only by this app is no use to it.
    private let hasServiceSettings: () -> Bool
    @ObservationIgnored private var task: Task<Void, Never>?

    init(activation: ActivationModel, clock: any WallClock, hasServiceSettings: @escaping () -> Bool) {
        self.activation = activation
        self.clock = clock
        self.hasServiceSettings = hasServiceSettings
        activation.onDNSProxyActive = { [weak self] in self?.settingsMayHaveChanged() }
    }

    /// The settings may differ from the ones the proxy runs with: they changed, the service's copy arrived, or the installed parts are known now.
    func settingsMayHaveChanged() {
        task?.cancel()
        guard hasServiceSettings() else {
            isApplying = false
            return
        }
        isApplying = true
        task = Task { [clock] in
            try? await clock.sleep(for: Self.pause)
            guard !Task.isCancelled else { return }
            if await activation.applyDNSSettings() { await waitForTheProxy() }
            // A later change cancelled this one and says itself when it is done.
            if !Task.isCancelled { isApplying = false }
        }
    }

    private func waitForTheProxy() async {
        let deadline = clock.uptime() + Self.patience
        while !Task.isCancelled, !activation.dnsSettingsAreApplied, clock.uptime() < deadline { try? await clock.sleep(for: Self.lookAgain) }
    }

    /// What the page says about one of its servers: those for every profile, or the own ones of `profile`. Only one set is in use. The own
    /// servers of a profile that is off say nothing.
    func status(isBackup: Bool, profile: String? = nil, in dns: DNSSettings, activeProfileID: String?) -> ResolverStatus? {
        let inUse = activeProfileID.flatMap { dns.mode(forProfile: $0) == .ownResolver ? $0 : nil }
        guard inUse == profile else { return profile == nil ? .inactive : nil }
        return status(isBackup: isBackup, encrypting: dns.isEncrypting(activeProfileID: activeProfileID))
    }

    /// The same for the servers in use.
    func status(isBackup: Bool, encrypting: Bool) -> ResolverStatus {
        guard encrypting, activation.state(.dnsProxy).isActive else { return .inactive }
        if isApplying && !activation.dnsSettingsAreApplied { return .applying }
        guard activation.dnsSettingsAreApplied else { return .notApplied }
        return isBackup ? .idle : .active
    }
}
