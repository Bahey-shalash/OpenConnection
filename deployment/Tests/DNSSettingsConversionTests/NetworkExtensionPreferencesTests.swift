import Foundation
import XCTest

/// Pins the Network Extension preferences the app writes for the filter and the DNS proxy (invariants.md D63), from the controller's source.
/// The controller holds `NEFilterManager.shared()` and `NEDNSProxyManager.shared()` directly, so these are source-level pins, not behaviour.
final class NetworkExtensionPreferencesTests: XCTestCase {
    /// Pins invariants.md D63: the filter manager's description, organization, socket filtering on, packet filtering off, firewall grade, and
    /// the data provider bundle identifier.
    func testFilterManagerPreferences() throws {
        let controller = try GoldenFile.repository("deployment/Sources/DeploymentController.swift")
        XCTAssertTrue(controller.contains(#"self.filterManager.localizedDescription = "OpenConnection application firewall""#))
        XCTAssertTrue(controller.contains(#"configuration.organization = "OpenConnection""#))
        XCTAssertTrue(controller.contains("configuration.filterSockets = true"))
        XCTAssertTrue(controller.contains("configuration.filterPackets = false"))
        XCTAssertTrue(controller.contains("self.filterManager.grade = .firewall"))
        XCTAssertTrue(controller.contains("configuration.filterDataProviderBundleIdentifier = self.extensionIdentifier"))
        XCTAssertTrue(controller.contains("private let extensionIdentifier = ServiceNames.filterBundleIdentifier"))
    }

    /// Pins invariants.md D63: the DNS proxy manager's description, its provider bundle identifier and the settings key the proxy's
    /// configuration is stored under.
    func testDNSProxyPreferences() throws {
        let controller = try GoldenFile.repository("deployment/Sources/DeploymentController.swift")
        XCTAssertTrue(controller.contains(#"self.dnsProxyManager.localizedDescription = "OpenConnection DNS proxy""#))
        XCTAssertTrue(controller.contains("proxyProtocol.providerBundleIdentifier = self.extensionIdentifier"))
        XCTAssertTrue(controller.contains("proxyProtocol.providerConfiguration = settings.providerConfiguration()"))
        let settings = try GoldenFile.repository("platform/DNSProxyCore/DNSProxySettings.swift")
        XCTAssertTrue(settings.contains(#"static let optionsKey = "OpenConnectionDNSProxySettings""#))
        XCTAssertTrue(settings.contains("func providerConfiguration() -> [String: Any] { [Self.optionsKey: dictionary()] }"))
    }
}
