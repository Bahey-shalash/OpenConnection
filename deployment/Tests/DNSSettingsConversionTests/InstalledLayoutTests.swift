import Foundation
import Testing

/// Pins the installed layout of `OpenConnection.app` (invariants.md D62): where the copy phases place the daemon, the tool, the extensions,
/// the launchd job, the geolocation seed and the resources, and the paths the installer and the command line tool read.
struct InstalledLayoutTests {
    private func project() throws -> String {
        try DeploymentFiles.deploymentText("OpenConnection.xcodeproj/project.pbxproj")
    }

    /// Pins invariants.md D62: the copy phases use these destinations: extensions under `Contents/Library/SystemExtensions`, the launchd job
    /// under `Contents/Library/LaunchDaemons`, the command line tool under `Contents/Helpers`, and the embedded products by name.
    @Test(
        "the project has a copy phase for each embedded product and destination",
        arguments: [
            #"name = "Embed filter";"#, #"name = "Embed daemon";"#, #"name = "Embed command line tool";"#, #"name = "Embed daemon registration";"#,
            "dstPath = Contents/Library/SystemExtensions;", "dstPath = Contents/Library/LaunchDaemons;", "dstPath = Contents/Helpers;",
            "local.openconnection.filter.systemextension in Embed filter", "geoip.ocgeo in Embed geolocation seed"
        ])
    func projectHasTheCopyPhase(entry: String) throws {
        #expect(try project().contains(entry))
    }

    /// Pins invariants.md D62: the daemon, its two suffix lists and the geolocation seed go under `Contents/Library/LaunchServices`.
    @Test("four copy phases place the daemon, its suffix lists and the geolocation seed under LaunchServices")
    func fourCopyPhasesTargetLaunchServices() throws {
        #expect(
            try project().components(separatedBy: "dstPath = Contents/Library/LaunchServices;").count - 1 == 4,
            "the daemon, its two suffix lists and the geolocation seed")
    }

    /// Pins invariants.md D62: the resources the app bundles are the settings template, the attribution, the blocklists and the suffix list.
    @Test(
        "the app bundles the settings template, attribution, blocklists and suffix list",
        arguments: [
            "DaemonSettings.template.json in Resources", "ATTRIBUTION.txt in Resources", "blocklists in Resources",
            "public_suffix_list.dat in Resources"
        ])
    func appBundlesTheResource(resource: String) throws {
        #expect(try project().contains(resource), "\(resource)")
    }

    /// Pins invariants.md D62: the installer reads the daemon and the template from the app, and the command line tool detects its
    /// signing team only from a path inside `.app/Contents/Helpers/`.
    @Test("the installer reads the daemon and the template from the app and the tool detects its team from Helpers")
    func installerAndToolPaths() throws {
        let installer = try DeploymentFiles.deploymentText("install-local.sh")
        #expect(installer.contains("DAEMON=$APP/Contents/Library/LaunchServices/openconnection-daemon"))
        #expect(installer.contains(#"install -o root -g wheel -m 0600 "$APP/Contents/Resources/DaemonSettings.template.json" "$DIR/settings.json""#))
        #expect(installer.contains("DIR=$(identity paths.dataDirectory)"))
        let identities = try DeploymentFiles.json("identities.json")
        #expect((identities["paths"] as? [String: String])?["dataDirectory"] == "/Library/Application Support/OpenConnection")
        #expect(try DeploymentFiles.repository("cli/Sources/OpenConnectionCLI/LiveEnvironment.swift").contains(".app/Contents/Helpers/"))
    }

    /// Pins invariants.md D58 and D62: the generator's system extension install path and the extension bundle names it looks up.
    @Test(
        "the generator names the extension, helper and LaunchServices locations",
        arguments: [
            "SYSTEM_EXTENSIONS_INSTALL_PATH = '$(CONTENTS_FOLDER_PATH)/Library/SystemExtensions'", "'Contents/Library/SystemExtensions'",
            "'Contents/Helpers'", "'Contents/Library/LaunchServices'"
        ])
    func generatorNamesTheLocation(location: String) throws {
        #expect(try DeploymentFiles.deploymentText("generate.py").contains(location), "\(location)")
    }
}
