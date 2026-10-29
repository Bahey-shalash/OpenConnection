import Foundation
import XCTest

/// Pins the installed layout of `OpenConnection.app` (invariants.md D62): where the copy phases place the daemon, the tool, the extensions,
/// the launchd job, the geolocation seed and the resources, and the paths the installer and the command line tool read.
final class InstalledLayoutTests: XCTestCase {
    private func project() throws -> String {
        String(decoding: try GoldenFile.deployment("OpenConnection.xcodeproj/project.pbxproj"), as: UTF8.self)
    }

    /// Pins invariants.md D62: the copy phases use these destinations: extensions under `Contents/Library/SystemExtensions`, the daemon, the
    /// suffix lists and the geolocation seed under `Contents/Library/LaunchServices`, the launchd job under `Contents/Library/LaunchDaemons`, and
    /// the command line tool under `Contents/Helpers`.
    func testCopyPhaseDestinations() throws {
        let text = try project()
        XCTAssertTrue(text.contains(#"name = "Embed filter";"#))
        XCTAssertTrue(text.contains(#"name = "Embed daemon";"#))
        XCTAssertTrue(text.contains(#"name = "Embed command line tool";"#))
        XCTAssertTrue(text.contains(#"name = "Embed daemon registration";"#))
        XCTAssertTrue(text.contains("dstPath = Contents/Library/SystemExtensions;"))
        XCTAssertTrue(text.contains("dstPath = Contents/Library/LaunchDaemons;"))
        XCTAssertTrue(text.contains("dstPath = Contents/Helpers;"))
        XCTAssertEqual(
            text.components(separatedBy: "dstPath = Contents/Library/LaunchServices;").count - 1, 4,
            "the daemon, its two suffix lists and the geolocation seed")
        XCTAssertTrue(text.contains("local.openconnection.filter.systemextension in Embed filter"))
        XCTAssertTrue(text.contains("geoip.ocgeo in Embed geolocation seed"))
    }

    /// Pins invariants.md D62: the resources the app bundles are the settings template, the attribution, the blocklists and the suffix list.
    func testBundledResources() throws {
        let text = try project()
        for resource in [
            "DaemonSettings.template.json in Resources", "ATTRIBUTION.txt in Resources", "blocklists in Resources",
            "public_suffix_list.dat in Resources"
        ] {
            XCTAssertTrue(text.contains(resource), resource)
        }
    }

    /// Pins invariants.md D62: the installer reads the daemon and the template from the app, and the command line tool detects its
    /// signing team only from a path inside `.app/Contents/Helpers/`.
    func testInstallerAndToolPaths() throws {
        let installer = String(decoding: try GoldenFile.deployment("install-local.sh"), as: UTF8.self)
        XCTAssertTrue(installer.contains("DAEMON=$APP/Contents/Library/LaunchServices/openconnection-daemon"))
        XCTAssertTrue(installer.contains(#"install -o root -g wheel -m 0600 "$APP/Contents/Resources/DaemonSettings.template.json" "$DIR/settings.json""#))
        XCTAssertTrue(installer.contains("DIR=$(identity paths.dataDirectory)"))
        let identities = try GoldenFile.json("identities.json")
        XCTAssertEqual((identities["paths"] as? [String: String])?["dataDirectory"], "/Library/Application Support/OpenConnection")
        XCTAssertTrue(try GoldenFile.repository("cli/Sources/OpenConnectionCLI/LiveEnvironment.swift").contains(".app/Contents/Helpers/"))
    }

    /// Pins invariants.md D58 and D62: the generator's system extension install path and the extension bundle names it looks up.
    func testGeneratorNamesTheExtensionLocations() throws {
        let generator = String(decoding: try GoldenFile.deployment("generate.py"), as: UTF8.self)
        XCTAssertTrue(generator.contains("SYSTEM_EXTENSIONS_INSTALL_PATH = '$(CONTENTS_FOLDER_PATH)/Library/SystemExtensions'"))
        XCTAssertTrue(generator.contains("'Contents/Library/SystemExtensions'"))
        XCTAssertTrue(generator.contains("'Contents/Helpers'"))
        XCTAssertTrue(generator.contains("'Contents/Library/LaunchServices'"))
    }
}
