import Foundation
import SharedTestSupport
import Testing

@testable import DNSSettingsConversion

/// The Endpoint Security availability text and path (`EndpointSecurityAvailability` in `Sources/DeploymentSupport.swift`, BUG-DEP-03).
struct EndpointSecurityAvailabilityTests {
    private let scratch = ScratchFolder("deployment-endpoint-security")

    private func appBundle(withEndpointSecurity: Bool) throws -> URL {
        let app = try scratch.directory().appendingPathComponent("OpenConnection.app")
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        if withEndpointSecurity {
            try FileManager.default.createDirectory(
                at: app.appendingPathComponent(EndpointSecurityAvailability.extensionPath), withIntermediateDirectories: true)
        }
        return app
    }

    /// Pins BUG-DEP-03: a build that carries the extension is told why it cannot run (not entitled), not that it has no extension.
    @Test("a build that carries the extension is told it is not entitled")
    func bundleWithTheExtensionIsToldItIsNotEntitled() throws {
        let with = EndpointSecurityAvailability.reason(appBundle: try appBundle(withEndpointSecurity: true))
        #expect(with.contains("not entitled"), "\(with)")
        #expect(with.contains("com.apple.developer.endpoint-security.client"), "\(with)")
        #expect(!with.contains("has no Endpoint Security extension"), "\(with)")
    }

    /// Pins BUG-DEP-03: a build without the extension still says so. Both texts are true for their build.
    @Test("a build without the extension says it has none")
    func bundleWithoutTheExtensionSaysItHasNone() throws {
        let without = EndpointSecurityAvailability.reason(appBundle: try appBundle(withEndpointSecurity: false))
        #expect(without == "This build has no Endpoint Security extension.")
    }

    /// The extension path the check looks for is the one `verify.py` checks, and the activator uses the check.
    @Test("the extension path is the one the verifier checks and the activator uses the check")
    func extensionPathMatchesTheVerifierAndTheActivatorUsesIt() throws {
        let verifier = try DeploymentFiles.repository("deployment/verify.py")
        #expect(
            verifier.contains(
                "ENDPOINT_SECURITY_BUNDLE_PATH = 'Contents/Library/SystemExtensions/' + ENDPOINT_SECURITY_BUNDLE_IDENTIFIER + '.systemextension'"))
        let identifiers = try #require(DeploymentFiles.json("identities.json")["bundleIdentifiers"] as? [String: String])
        let identifier = try #require(identifiers["endpointSecurity"])
        #expect(EndpointSecurityAvailability.extensionPath == "Contents/Library/SystemExtensions/\(identifier).systemextension")
        let activator = try DeploymentFiles.repository("deployment/Sources/DeploymentActivator.swift")
        #expect(activator.contains("EndpointSecurityAvailability.reason(appBundle: Bundle.main.bundleURL)"))
        #expect(!activator.contains(".unavailable(\"this build has no Endpoint Security extension.\")"))
    }
}
