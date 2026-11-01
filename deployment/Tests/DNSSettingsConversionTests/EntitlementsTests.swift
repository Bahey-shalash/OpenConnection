import Foundation
import Testing

/// Pins the entitlements the generator writes (invariants.md D55): the App Group, the Network Extension values, the system extension
/// install right, and the Endpoint Security client right, which only the Endpoint Security extension carries.
struct EntitlementsTests {
    /// Pins invariants.md D55: the app may install system extension and has the App Group, and its Network Extension values are the
    /// development forms for a development build.
    @Test("the app may install system extensions and shares the App Group")
    func appInstallsSystemExtensionsAndSharesTheGroup() throws {
        let app = try DeploymentFiles.plist("Config/App.entitlements")
        #expect(app["com.apple.developer.system-extension.install"] as? Bool == true)
        #expect(app["com.apple.developer.networking.networkextension"] as? [String] == ["content-filter-provider", "dns-proxy"])
        #expect(app["com.apple.security.application-groups"] as? [String] == ["$(TeamIdentifierPrefix)local.openconnection"])
        #expect(app["com.apple.developer.endpoint-security.client"] == nil)
    }

    /// Pins invariants.md D55: the filter is unsandboxed, shares the App Group, and carries no Endpoint Security right.
    @Test("the filter is unsandboxed, shares the App Group and has no Endpoint Security right")
    func filterIsUnsandboxedAndSharesTheGroup() throws {
        let filter = try DeploymentFiles.plist("Config/Filter.entitlements")
        #expect(filter["com.apple.security.app-sandbox"] as? Bool == false)
        #expect(filter["com.apple.developer.networking.networkextension"] as? [String] == ["content-filter-provider", "dns-proxy"])
        #expect(filter["com.apple.security.application-groups"] as? [String] == ["$(TeamIdentifierPrefix)local.openconnection"])
        #expect(filter["com.apple.developer.endpoint-security.client"] == nil)
        #expect(filter["com.apple.developer.system-extension.install"] == nil)
    }

    /// Pins invariants.md D55: the Endpoint Security extension is an ES client only, unsandboxed, and the right is granted to it alone.
    @Test("the Endpoint Security right is granted to the extension alone")
    func endpointSecurityRightIsOnlyOnTheExtension() throws {
        let endpointSecurity = try DeploymentFiles.plist("Config/EndpointSecurity.entitlements")
        #expect(endpointSecurity["com.apple.developer.endpoint-security.client"] as? Bool == true)
        #expect(endpointSecurity["com.apple.security.app-sandbox"] as? Bool == false)
        #expect(Set(endpointSecurity.keys) == ["com.apple.developer.endpoint-security.client", "com.apple.security.app-sandbox"])
    }

    /// Pins invariants.md D55: a Developer ID build carries the `-systemextension` forms of the Network Extension values in the app and
    /// the filter, with the same App Group.
    @Test("a Developer ID build uses the system extension forms in the app and the filter", arguments: ["App", "Filter"])
    func developerIDBuildUsesTheSystemExtensionForms(name: String) throws {
        let entitlements = try DeploymentFiles.plist("Config/\(name).entitlements", signing: .developerID)
        #expect(
            entitlements["com.apple.developer.networking.networkextension"] as? [String]
                == ["content-filter-provider-systemextension", "dns-proxy-systemextension"], "\(name)")
        #expect(entitlements["com.apple.security.application-groups"] as? [String] == ["$(TeamIdentifierPrefix)local.openconnection"], "\(name)")
    }
}
