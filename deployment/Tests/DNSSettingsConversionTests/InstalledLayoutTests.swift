import Foundation
import Testing

/// Pins the installed layout of `OpenConnection.app` (invariants.md D62): where the copy phases place the daemon, the tool, the extensions,
/// the launchd job, the geolocation seed and the resources, and the paths the command line tool reads.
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
            "local.openconnection.filter.systemextension in Embed filter"
        ])
    func projectHasTheCopyPhase(entry: String) throws {
        #expect(try project().contains(entry))
    }

    /// Pins invariants.md D62: the daemon, its two suffix lists and the geolocation seed go under `Contents/Library/LaunchServices`. The seed is
    /// too big for the repository, and `generate.py` leaves its phase out where it has not been built.
    @Test("copy phases place the daemon, its suffix lists and the geolocation seed under LaunchServices")
    func copyPhasesTargetLaunchServices() throws {
        let project = try project()
        #expect(
            project.components(separatedBy: "dstPath = Contents/Library/LaunchServices;").count - 1
                == (project.contains(#"name = "Embed geolocation seed";"#) ? 4 : 3))
    }

    private static let hasGeolocationSeed = FileManager.default.fileExists(
        atPath: DeploymentFiles.repositoryRoot.appendingPathComponent("geo-lookup/Data/geoip.ocgeo").path)

    /// Pins invariants.md D62: a geolocation seed that has been built is embedded.
    @Test("a geolocation seed that is there is embedded", .enabled(if: hasGeolocationSeed, "geo-lookup/Data/geoip.ocgeo has not been built"))
    func geolocationSeedIsEmbedded() throws {
        #expect(try project().contains("geoip.ocgeo in Embed geolocation seed"))
    }

    /// Pins invariants.md D62: the resources the app bundles are the attribution, the blocklists and the suffix list.
    @Test(
        "the app bundles the attribution, blocklists and suffix list",
        arguments: [
            "ATTRIBUTION.txt in Resources", "blocklists in Resources", "public_suffix_list.dat in Resources"
        ])
    func appBundlesTheResource(resource: String) throws {
        #expect(try project().contains(resource), "\(resource)")
    }

    /// Pins invariants.md D17: the service's settings come from its own code. A settings file in the app would be one that whoever may write
    /// to the Applications folder can change.
    @Test("the app bundles no settings for the service")
    func appBundlesNoServiceSettings() throws {
        #expect(!(try DeploymentFiles.deploymentText("project.json").contains("DaemonSettings.template")))
        #expect(!(try project().contains("DaemonSettings.template")))
    }

    /// Pins invariants.md D62: the data folder is the one name every script reads, and the command line tool detects its signing team only
    /// from a path inside `.app/Contents/Helpers/`.
    @Test("the scripts share one data folder and the tool detects its team from Helpers")
    func dataFolderAndToolPath() throws {
        #expect(try DeploymentFiles.deploymentText("uninstall-local.sh").contains("DIR=$(identity paths.dataDirectory)"))
        let identities = try DeploymentFiles.json("identities.json")
        let folder = try #require((identities["paths"] as? [String: String])?["dataDirectory"])
        #expect(folder == "/Library/Application Support/OpenConnection")
        #expect(try DeploymentFiles.repository("policy-wire/Sources/PolicyWire/ServiceNames.swift").contains("\"\(folder)\""))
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
