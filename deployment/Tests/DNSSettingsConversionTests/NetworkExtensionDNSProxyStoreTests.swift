import Foundation
import NetworkExtension
import Testing

@testable import DNSSettingsConversion

/// The provider protocol `NetworkExtensionDNSProxyStore` hands the system (Sources/DeploymentPlatform.swift). Only the pure mapping runs: the shared
/// `NEDNSProxyManager` needs the system and its entitlement, so what the adapter writes on it is a source pin in `DeploymentControllerGoldenTests`.
@MainActor
struct NetworkExtensionDNSProxyStoreTests {
    @Test("the provider protocol carries the DNS proxy configuration's provider and settings")
    func providerProtocolCarriesTheDNSProxyConfiguration() {
        let configuration = DNSProxyConfiguration(
            description: "OpenConnection DNS proxy", providerBundleIdentifier: "local.openconnection.filter",
            providerConfiguration: ["OpenConnectionDNSProxySettings": ["schemaVersion": 1]])
        let provider = NetworkExtensionDNSProxyStore.providerProtocol(for: configuration)
        #expect(provider.providerBundleIdentifier == "local.openconnection.filter")
        let stored = provider.providerConfiguration ?? [:]
        #expect(NSDictionary(dictionary: stored).isEqual(to: configuration.providerConfiguration))
    }
}
