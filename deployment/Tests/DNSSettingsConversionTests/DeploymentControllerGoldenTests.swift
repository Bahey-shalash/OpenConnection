import Foundation
import Testing

/// Pins what the platform adapters write on the system's own objects, as text (invariants.md D63). `DeploymentControllerTests` runs the
/// controller on fakes and `NetworkExtensionFilterStoreTests` and `NetworkExtensionDNSProxyStoreTests` build the provider objects, but the
/// shared `NEFilterManager` and `NEDNSProxyManager` cannot be had without the system, so the lines that set a manager's own properties
/// (`Sources/DeploymentPlatform.swift`) and the key the proxy's settings are stored under stay source-level pins.
struct DeploymentControllerGoldenTests {
    /// The part of `DeploymentPlatform.swift` that holds the declaration starting with `start`, up to `end`.
    private func platform(from start: String, to end: String) throws -> String {
        let source = try DeploymentFiles.repository("deployment/Sources/DeploymentPlatform.swift")
        let from = try #require(source.range(of: start))
        let to = try #require(source.range(of: end, range: from.upperBound..<source.endIndex))
        return String(source[from.lowerBound..<to.lowerBound])
    }

    /// Pins invariants.md D63: the filter manager's description, grade and enabled flag, and its provider configuration, as the filter
    /// adapter writes them. The values come from the controller (`DeploymentControllerTests`).
    @Test(
        "the filter adapter writes the manager's provider configuration, description, firewall grade and enabled flag",
        arguments: [
            "manager.providerConfiguration = Self.providerConfiguration(for: configuration)", "manager.localizedDescription = configuration.description",
            "manager.grade = .firewall", "manager.isEnabled = true"
        ])
    func filterAdapterWritesTheManagerPreference(line: String) throws {
        let adapter = try platform(from: "final class NetworkExtensionFilterStore", to: "final class NetworkExtensionDNSProxyStore")
        #expect(adapter.contains(line), "\(line)")
    }

    /// Pins invariants.md D63: the DNS proxy manager's provider protocol, description and enabled flag, as the DNS proxy adapter writes them.
    @Test(
        "the DNS proxy adapter writes the manager's provider protocol, description and enabled flag",
        arguments: [
            "manager.providerProtocol = Self.providerProtocol(for: configuration)", "manager.localizedDescription = configuration.description",
            "manager.isEnabled = true", "manager.isEnabled = false"
        ])
    func dnsProxyAdapterWritesTheManagerPreference(line: String) throws {
        let adapter = try platform(from: "final class NetworkExtensionDNSProxyStore", to: "final class ServiceManagementDaemon")
        #expect(adapter.contains(line), "\(line)")
    }

    /// Pins invariants.md D63: the settings key the proxy's configuration is stored under.
    @Test("the DNS proxy settings are stored under the key the controller writes")
    func dnsProxyConfigurationKey() throws {
        let settings = try DeploymentFiles.repository("filter-platform/DNSProxyCore/DNSProxySettings.swift")
        #expect(settings.contains(#"static let optionsKey = "OpenConnectionDNSProxySettings""#))
        #expect(settings.contains("func providerConfiguration() -> [String: Any] { [Self.optionsKey: dictionary()] }"))
    }
}
