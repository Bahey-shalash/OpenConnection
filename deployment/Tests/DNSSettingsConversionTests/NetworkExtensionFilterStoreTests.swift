import NetworkExtension
import Testing

@testable import DNSSettingsConversion

/// The provider configuration `NetworkExtensionFilterStore` hands the system (Sources/DeploymentPlatform.swift). Only the pure mapping runs: the
/// shared `NEFilterManager` needs the system and its entitlement, so what the adapter writes on it is a source pin in `DeploymentControllerGoldenTests`.
@MainActor
struct NetworkExtensionFilterStoreTests {
    @Test(
        "the provider configuration carries the filter configuration's filtering, provider and organization",
        arguments: [
            FilterConfiguration(
                description: "OpenConnection application firewall", organization: "OpenConnection", filterSockets: true, filterPackets: false,
                providerBundleIdentifier: "local.openconnection.filter"),
            FilterConfiguration(
                description: "other", organization: "Other", filterSockets: false, filterPackets: true, providerBundleIdentifier: "com.example.other")
        ])
    func providerConfigurationCarriesTheFilterConfiguration(configuration: FilterConfiguration) {
        let provider = NetworkExtensionFilterStore.providerConfiguration(for: configuration)
        #expect(provider.filterSockets == configuration.filterSockets)
        #expect(provider.filterPackets == configuration.filterPackets)
        #expect(provider.filterDataProviderBundleIdentifier == configuration.providerBundleIdentifier)
        #expect(provider.organization == configuration.organization)
    }
}
