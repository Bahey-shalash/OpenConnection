import Clocks
import Foundation
import Observation

/// Hands the DNS settings to the running DNS proxy after they changed, whoever changed them: a switch on the page, an undo, a restored backup or the
/// service's copy. The proxy reads its settings only when it starts, so without this a changed setting would show and do nothing.
@MainActor @Observable public final class DNSSettingsFollower {
    /// From a change until the proxy was told, or could not be.
    public private(set) var isApplying = false
    /// The pause before a change is handed over: an address being typed is a change per key, and each one would restart the proxy.
    static let pause: TimeInterval = 1
    private let activation: ActivationModel
    private let clock: any WallClock
    /// Whether the settings are the service's. The proxy reads them there, so a copy kept only by this app is no use to it.
    private let hasServiceSettings: () -> Bool
    @ObservationIgnored private var task: Task<Void, Never>?

    init(activation: ActivationModel, clock: any WallClock, hasServiceSettings: @escaping () -> Bool) {
        self.activation = activation
        self.clock = clock
        self.hasServiceSettings = hasServiceSettings
    }

    /// The settings may differ from the ones the proxy runs with: they changed, the service's copy arrived, or the installed parts are known now.
    func settingsMayHaveChanged() {
        task?.cancel()
        activation.readDNSSettingsState()
        guard hasServiceSettings() else {
            isApplying = false
            return
        }
        isApplying = true
        task = Task { [clock] in
            try? await clock.sleep(for: Self.pause)
            guard !Task.isCancelled else { return }
            await activation.applyDNSSettings()
            // A later change cancelled this one and says itself when it is done.
            if !Task.isCancelled { isApplying = false }
        }
    }

    /// What the page says about a server the settings name.
    func status(isBackup: Bool, encrypting: Bool) -> ResolverStatus {
        guard encrypting, activation.state(.dnsProxy).isActive else { return .inactive }
        if isApplying && !activation.dnsSettingsAreApplied { return .applying }
        guard activation.dnsSettingsAreApplied else { return .notApplied }
        return isBackup ? .idle : .active
    }
}
