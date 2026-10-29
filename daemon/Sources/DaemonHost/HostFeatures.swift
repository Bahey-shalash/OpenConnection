import Foundation

/// Which optional parts of the host run for a given settings file. Pure: it reads the switches and applies their defaults, nothing else,
/// so the decision is tested without a Keychain, a store or a folder. Everything is on by default except geolocation updates, which
/// need `geoUpdatesEnabled` and locations: by default the daemon never reaches a server of its own accord.
struct HostFeatures: Equatable, Sendable {
    /// Stored code requirements guard against an application changing under a rule (application change protection).
    var applicationChangeProtection = true
    var networkDiscovery = true
    var subscriptions = true
    var geo = true
    var geoUpdates = false

    init() {}

    init(settings: DaemonSettings) {
        applicationChangeProtection = settings.switches.applicationChangeProtection ?? true
        networkDiscovery = settings.switches.networkDiscoveryEnabled ?? true
        subscriptions = settings.switches.subscriptionsEnabled ?? true
        geo = settings.switches.geoEnabled ?? true
        geoUpdates = geo && (settings.switches.geoUpdatesEnabled ?? false)
    }
}
