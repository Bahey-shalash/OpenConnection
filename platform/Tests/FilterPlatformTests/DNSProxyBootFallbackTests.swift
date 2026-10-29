import XCTest
import Foundation
import NetworkExtension
import DNSResolver
@testable import DNSProxyCore
@testable import FilterPlatform

/// What the DNS proxy falls back to at boot, and where system resolvers come from (N18, N19).
final class DNSProxyBootFallbackTests: XCTestCase {
    /// Pins invariants.md N18: the options the provider builds when no settings are stored start the proxy in system-resolver mode.
    /// (The provider's `startProxy` itself needs the signed bundle metadata and the NetworkExtension entitlement, so only the
    /// fallback value it passes to `start(options:)` is reachable.)
    func testTheBootFallbackOptionsRunInSystemResolverMode() throws {
        let options = [DNSProxySettings.optionsKey: DNSProxySettings(source: .system).dictionary()]
        let settings = try DNSProxySettings(options: options)
        XCTAssertEqual(settings.source, .system)
        XCTAssertEqual(settings.routingTable.base, .system)
        XCTAssertTrue(settings.recordAttribution, "names are still attributed")
        XCTAssertTrue(settings.exceptions.isEmpty)
        XCTAssertThrowsError(try DNSProxySettings(options: nil)) { XCTAssertEqual($0 as? DNSProxySettingsError, .missing) }
    }

    /// Pins invariants.md N19: the NetworkExtension view wins over the global configuration, and an empty one is not enough.
    /// (The `State:/Network/Global/DNS` read has no seam, so the fallback branch is not exercised.)
    func testTheNetworkExtensionViewIsUsedBeforeTheGlobalConfiguration() throws {
        let current = try XCTUnwrap(DNSProxySystemResolvers.current([NEDNSSettings(servers: ["192.0.2.1", "192.0.2.2"])]))
        XCTAssertEqual(current.primary, try ResolverEndpoint(kind: .udp, host: "192.0.2.1"))
        XCTAssertEqual(current.secondary, try ResolverEndpoint(kind: .udp, host: "192.0.2.2"))
        XCTAssertThrowsError(try DNSProxySystemResolvers.endpoints(from: [NEDNSSettings(servers: [])]))
    }
}
