import Foundation
import XCTest

/// Pins the entitlements the generator writes (invariants.md D55): the App Group, the Network Extension values, the system extension
/// install right, and the Endpoint Security client right, which only the Endpoint Security extension carries.
final class EntitlementsTests: XCTestCase {
    /// Pins invariants.md D55: the app may install system extension and has the App Group, and its Network Extension values are the
    /// development forms for a development build.
    func testAppEntitlements() throws {
        let app = try GoldenFile.plist("Config/App.entitlements")
        XCTAssertEqual(app["com.apple.developer.system-extension.install"] as? Bool, true)
        XCTAssertEqual(app["com.apple.developer.networking.networkextension"] as? [String], ["content-filter-provider", "dns-proxy"])
        XCTAssertEqual(app["com.apple.security.application-groups"] as? [String], ["$(TeamIdentifierPrefix)local.openconnection"])
        XCTAssertNil(app["com.apple.developer.endpoint-security.client"])
    }

    /// Pins invariants.md D55: the filter is unsandboxed, shares the App Group, and carries no Endpoint Security right.
    func testFilterEntitlements() throws {
        let filter = try GoldenFile.plist("Config/Filter.entitlements")
        XCTAssertEqual(filter["com.apple.security.app-sandbox"] as? Bool, false)
        XCTAssertEqual(filter["com.apple.developer.networking.networkextension"] as? [String], ["content-filter-provider", "dns-proxy"])
        XCTAssertEqual(filter["com.apple.security.application-groups"] as? [String], ["$(TeamIdentifierPrefix)local.openconnection"])
        XCTAssertNil(filter["com.apple.developer.endpoint-security.client"])
        XCTAssertNil(filter["com.apple.developer.system-extension.install"])
    }

    /// Pins invariants.md D55: the Endpoint Security extension is an ES client only, unsandboxed, and the right is granted to it alone.
    func testEndpointSecurityEntitlementIsOnlyOnTheExtension() throws {
        let endpointSecurity = try GoldenFile.plist("Config/EndpointSecurity.entitlements")
        XCTAssertEqual(endpointSecurity["com.apple.developer.endpoint-security.client"] as? Bool, true)
        XCTAssertEqual(endpointSecurity["com.apple.security.app-sandbox"] as? Bool, false)
        XCTAssertEqual(Set(endpointSecurity.keys), ["com.apple.developer.endpoint-security.client", "com.apple.security.app-sandbox"])
    }

    /// Pins invariants.md D55: a Developer ID build carries the `-systemextension` forms of the Network Extension values in the app and
    /// the filter, with the same App Group.
    func testDeveloperIDBuildUsesTheSystemExtensionForms() throws {
        for name in ["App", "Filter"] {
            let entitlements = try GoldenFile.plist("Config/\(name).entitlements", signing: .developerID)
            XCTAssertEqual(
                entitlements["com.apple.developer.networking.networkextension"] as? [String],
                ["content-filter-provider-systemextension", "dns-proxy-systemextension"], name)
            XCTAssertEqual(entitlements["com.apple.security.application-groups"] as? [String], ["$(TeamIdentifierPrefix)local.openconnection"], name)
        }
    }
}
