import Testing

@testable import DaemonHost

/// Pins the feature decisions as a pure value of the daemon settings.
struct HostFeaturesTests {
    private func settings(
        subscriptions: Bool? = nil, discovery: Bool? = nil, geo: Bool? = nil, geoUpdates: Bool? = nil, protection: Bool? = nil
    ) -> DaemonSettings {
        DaemonSettings(
            providerTeam: "A1B2C3D4E5", providerBundleIdentifier: "local.openconnection.provider", agentTeam: "A1B2C3D4E5",
            agentBundleIdentifier: "local.openconnection.agent", providerMachService: "local.openconnection.provider",
            agentMachService: "local.openconnection.agent", configurationPath: "/private/tmp/oc-composition/configuration.enc",
            historyPath: "/private/tmp/oc-composition/history.enc", keychainAccount: "master-v1", keyIdentifier: "configuration-v1",
            subscriptionsEnabled: subscriptions, networkDiscoveryEnabled: discovery, applicationChangeProtection: protection, geoEnabled: geo,
            geoUpdatesEnabled: geoUpdates)
    }

    /// With no switch set, everything is on except geolocation updates.
    @Test("with no switch set every feature is on except geolocation updates")
    func withNoSwitchSetEveryFeatureIsOnExceptGeolocationUpdates() {
        let features = HostFeatures(settings: settings())
        #expect(features == HostFeatures())
        #expect(features.applicationChangeProtection)
        #expect(features.networkDiscovery)
        #expect(features.subscriptions)
        #expect(features.geo)
        #expect(!features.geoUpdates)
    }

    /// Each switch turns off only its own feature, and geolocation updates need locations as well as their own switch.
    @Test("each switch turns off only its own feature")
    func eachSwitchTurnsOffOnlyItsOwnFeature() {
        #expect(!HostFeatures(settings: settings(subscriptions: false)).subscriptions)
        #expect(!HostFeatures(settings: settings(discovery: false)).networkDiscovery)
        #expect(!HostFeatures(settings: settings(protection: false)).applicationChangeProtection)
        #expect(HostFeatures(settings: settings(subscriptions: false, discovery: false, protection: false)).geo)
        #expect(HostFeatures(settings: settings(geo: true, geoUpdates: true)).geoUpdates)
        #expect(!HostFeatures(settings: settings(geo: false, geoUpdates: true)).geoUpdates)
        #expect(!HostFeatures(settings: settings(geo: false)).geo)
    }
}
