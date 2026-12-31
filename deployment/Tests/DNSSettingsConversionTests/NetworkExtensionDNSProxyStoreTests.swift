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

/// Which of the managers' errors say that there was nothing to remove. Both managers use the number 1 for it.
struct MissingConfigurationTests {
    @Test("only a removal of settings that are not there counts as done", arguments: [NEFilterErrorDomain, NEDNSProxyErrorDomain])
    func onlyMissingSettingsCountAsRemoved(domain: String) {
        #expect(saysNothingIsSaved(NSError(domain: domain, code: 1)))
        for other in 2...5 { #expect(!saysNothingIsSaved(NSError(domain: domain, code: other))) }
        #expect(!saysNothingIsSaved(NSError(domain: NSPOSIXErrorDomain, code: 1)))
    }
}
