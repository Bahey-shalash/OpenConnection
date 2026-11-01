import Foundation
import Testing

/// Pins the bundle identifiers of the shipped products (invariants.md D53) and the system extension naming (D58), from the generated
/// project spec, the generated Info.plists and the generator's source.
struct BundleIdentifierTests {
    private func targets() throws -> [String: Any] {
        try #require(DeploymentFiles.json("project.json")["targets"] as? [String: Any])
    }

    private func identifier(of target: String, in targets: [String: Any]) throws -> String {
        let settings = try #require((targets[target] as? [String: Any])?["settings"] as? [String: Any], "\(target)")
        return try #require((settings["base"] as? [String: Any])?["PRODUCT_BUNDLE_IDENTIFIER"] as? String, "\(target)")
    }

    /// Pins invariants.md D53: the app, filter, command line tool and daemon targets carry their identifiers.
    @Test(
        "a product target carries its bundle identifier",
        arguments: [
            ("OpenConnection", "local.openconnection.app"), ("OpenConnectionFilter", "local.openconnection.filter"),
            ("OpenConnectionCommandLine", "local.openconnection.cli"), ("OpenConnectionDaemon", "local.openconnection.daemon")
        ])
    func productTargetCarriesItsIdentifier(target: String, expected: String) throws {
        #expect(try identifier(of: target, in: targets()) == expected)
    }

    /// Pins invariants.md D53: every static module ships under `local.openconnection.module.<Name>`. The modules are the framework
    /// targets of the generated project, so they are read from it and a loop checks each.
    @Test("every static module ships under the module prefix")
    func staticModulesShipUnderTheModulePrefix() throws {
        let targets = try targets()
        let modules = targets.filter { ($0.value as? [String: Any])?["type"] as? String == "framework" }
        #expect(!modules.isEmpty)
        for name in modules.keys {
            #expect(try identifier(of: name, in: targets) == "local.openconnection.module." + name, "\(name)")
        }
    }

    /// Pins invariants.md D53 and CC-DEP-02: the generator takes the five identifiers from `identities.json` (it holds no literal of its
    /// own), the file carries the shipped values, and the generated project, which includes the Endpoint Security extension by default,
    /// names each of them on its target.
    @Test("the identifiers come from the identities file and the generated project names them")
    func identifiersComeFromTheIdentitiesFile() throws {
        let generator = try DeploymentFiles.deploymentText("generate.py")
        #expect(generator.contains("IDENTITIES_PATH = ROOT / 'identities.json'"))
        #expect(!generator.contains("'local.openconnection."), "generate.py must read the names from identities.json")
        let identifiers = try #require(DeploymentFiles.json("identities.json")["bundleIdentifiers"] as? [String: String])
        #expect(identifiers["app"] == "local.openconnection.app")
        #expect(identifiers["filter"] == "local.openconnection.filter")
        #expect(identifiers["endpointSecurity"] == "local.openconnection.endpointsecurity")
        #expect(identifiers["daemon"] == "local.openconnection.daemon")
        #expect(identifiers["cli"] == "local.openconnection.cli")
        #expect(identifiers["modulePrefix"] == "local.openconnection.module.")
        let endpointSecurity = try #require(targets()["OpenConnectionEndpointSecurity"] as? [String: Any])
        let settings = try #require((endpointSecurity["settings"] as? [String: Any])?["base"] as? [String: Any])
        #expect(settings["PRODUCT_BUNDLE_IDENTIFIER"] as? String == "local.openconnection.endpointsecurity")
    }

    /// Pins invariants.md D53: the Info.plists name the identifiers the build injects, except the daemon and the command line tool, which
    /// carry their own literal identifiers.
    @Test(
        "an Info.plist names the identifier the build injects, or its own for the daemon and the command line tool",
        arguments: [
            ("Config/AppInfo.plist", "$(PRODUCT_BUNDLE_IDENTIFIER)"), ("Config/FilterInfo.plist", "$(PRODUCT_BUNDLE_IDENTIFIER)"),
            ("Config/EndpointSecurityInfo.plist", "$(PRODUCT_BUNDLE_IDENTIFIER)"), ("Config/DaemonInfo.plist", "local.openconnection.daemon"),
            ("Config/CLIInfo.plist", "local.openconnection.cli")
        ])
    func infoPlistNamesItsIdentifier(file: String, expected: String) throws {
        #expect(try DeploymentFiles.plist(file)["CFBundleIdentifier"] as? String == expected, "\(file)")
    }

    /// Pins invariants.md D58: the filter's bundle is named `<bundle identifier>.systemextension` (the product name is the identifier), and
    /// the generator names the Endpoint Security bundle the same way.
    @Test("a system extension bundle is named after its identifier")
    func systemExtensionBundleIsNamedAfterItsIdentifier() throws {
        let filter = try #require(targets()["OpenConnectionFilter"] as? [String: Any])
        #expect(filter["productName"] as? String == "local.openconnection.filter")
        #expect(filter["type"] as? String == "system-extension")
        let generator = try DeploymentFiles.deploymentText("generate.py")
        #expect(generator.contains("ENDPOINT_SECURITY_BUNDLE_IDENTIFIER + '.systemextension'"))
        #expect(generator.contains("FILTER_BUNDLE_IDENTIFIER + '.systemextension'"))
    }
}
