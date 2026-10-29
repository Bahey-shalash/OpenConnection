import Foundation
import XCTest

/// Pins the bundle identifiers of the shipped products (invariants.md D53) and the system extension naming (D58), from the generated
/// project spec, the generated Info.plists and the generator's source.
final class BundleIdentifierTests: XCTestCase {
    /// Pins invariants.md D53: the app, filter, command line tool and daemon targets carry their five identifiers, and every static module
    /// ships under `local.openconnection.module.<Name>`.
    func testProductTargetsCarryTheirIdentifiers() throws {
        let targets = try XCTUnwrap(GoldenFile.json("project.json")["targets"] as? [String: Any])
        func identifier(_ target: String) throws -> String {
            let settings = try XCTUnwrap((targets[target] as? [String: Any])?["settings"] as? [String: Any], target)
            return try XCTUnwrap((settings["base"] as? [String: Any])?["PRODUCT_BUNDLE_IDENTIFIER"] as? String, target)
        }
        XCTAssertEqual(try identifier("OpenConnection"), "local.openconnection.app")
        XCTAssertEqual(try identifier("OpenConnectionFilter"), "local.openconnection.filter")
        XCTAssertEqual(try identifier("OpenConnectionCommandLine"), "local.openconnection.cli")
        XCTAssertEqual(try identifier("OpenConnectionDaemon"), "local.openconnection.daemon")
        let modules = targets.filter { ($0.value as? [String: Any])?["type"] as? String == "framework" }
        XCTAssertFalse(modules.isEmpty)
        for name in modules.keys {
            XCTAssertEqual(try identifier(name), "local.openconnection.module." + name, name)
        }
    }

    /// Pins invariants.md D53 and CC-DEP-02: the generator takes the five identifiers from `identities.json` (it holds no literal of its
    /// own), the file carries the shipped values, and the generated project, which includes the Endpoint Security extension by default,
    /// names each of them on its target.
    func testIdentifiersComeFromTheIdentitiesFile() throws {
        let generator = String(decoding: try GoldenFile.deployment("generate.py"), as: UTF8.self)
        XCTAssertTrue(generator.contains("IDENTITIES_PATH = ROOT / 'identities.json'"))
        XCTAssertFalse(generator.contains("'local.openconnection."), "generate.py must read the names from identities.json")
        let identifiers = try XCTUnwrap(GoldenFile.json("identities.json")["bundleIdentifiers"] as? [String: String])
        XCTAssertEqual(identifiers["app"], "local.openconnection.app")
        XCTAssertEqual(identifiers["filter"], "local.openconnection.filter")
        XCTAssertEqual(identifiers["endpointSecurity"], "local.openconnection.endpointsecurity")
        XCTAssertEqual(identifiers["daemon"], "local.openconnection.daemon")
        XCTAssertEqual(identifiers["cli"], "local.openconnection.cli")
        XCTAssertEqual(identifiers["modulePrefix"], "local.openconnection.module.")
        let targets = try XCTUnwrap(GoldenFile.json("project.json")["targets"] as? [String: Any])
        let endpointSecurity = try XCTUnwrap(targets["OpenConnectionEndpointSecurity"] as? [String: Any])
        let settings = try XCTUnwrap((endpointSecurity["settings"] as? [String: Any])?["base"] as? [String: Any])
        XCTAssertEqual(settings["PRODUCT_BUNDLE_IDENTIFIER"] as? String, "local.openconnection.endpointsecurity")
    }

    /// Pins invariants.md D53: the Info.plists name the identifiers the build injects, except the daemon and the command line tool, which
    /// carry their own literal identifiers.
    func testInfoPlistIdentifiers() throws {
        for file in ["Config/AppInfo.plist", "Config/FilterInfo.plist", "Config/EndpointSecurityInfo.plist"] {
            XCTAssertEqual(try GoldenFile.plist(file)["CFBundleIdentifier"] as? String, "$(PRODUCT_BUNDLE_IDENTIFIER)", file)
        }
        XCTAssertEqual(try GoldenFile.plist("Config/DaemonInfo.plist")["CFBundleIdentifier"] as? String, "local.openconnection.daemon")
        XCTAssertEqual(try GoldenFile.plist("Config/CLIInfo.plist")["CFBundleIdentifier"] as? String, "local.openconnection.cli")
    }

    /// Pins invariants.md D58: the filter's bundle is named `<bundle identifier>.systemextension` (the product name is the identifier), and
    /// the generator names the Endpoint Security bundle the same way.
    func testSystemExtensionBundleIsNamedAfterItsIdentifier() throws {
        let targets = try XCTUnwrap(GoldenFile.json("project.json")["targets"] as? [String: Any])
        let filter = try XCTUnwrap(targets["OpenConnectionFilter"] as? [String: Any])
        XCTAssertEqual(filter["productName"] as? String, "local.openconnection.filter")
        XCTAssertEqual(filter["type"] as? String, "system-extension")
        let generator = String(decoding: try GoldenFile.deployment("generate.py"), as: UTF8.self)
        XCTAssertTrue(generator.contains("ENDPOINT_SECURITY_BUNDLE_IDENTIFIER + '.systemextension'"))
        XCTAssertTrue(generator.contains("FILTER_BUNDLE_IDENTIFIER + '.systemextension'"))
    }
}
