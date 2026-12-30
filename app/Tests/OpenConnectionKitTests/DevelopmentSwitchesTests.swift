import Foundation
import Testing

@testable import OpenConnectionKit

/// The developer switches in a development build and in a distribution build.
struct DevelopmentSwitchesTests {
    private let environment = ["OPENCONNECTION_DEMO": "1", "OPENCONNECTION_STATE_DIR": "/state", "HOME": "/Users/x"]

    @Test("a development build sees its own variables and no others")
    func aDevelopmentBuildSeesItsOwnVariables() {
        let switches = DevelopmentSwitches(environment, compiledIn: true)
        #expect(switches["OPENCONNECTION_DEMO"] == "1")
        #expect(switches["HOME"] == nil)
        #expect(switches.all == ["OPENCONNECTION_DEMO": "1", "OPENCONNECTION_STATE_DIR": "/state"])
    }

    @Test("a distribution build sees none, and hands none to the copy that replaces it")
    func aDistributionBuildSeesNone() {
        let switches = DevelopmentSwitches(environment, compiledIn: false)
        #expect(switches.all.isEmpty)
        #expect(switches["OPENCONNECTION_DEMO"] == nil)
        #expect(RenewalArgument.environment(from: switches).isEmpty)
        #expect(AppLocations.backupDirectory(switches: switches) == AppLocations.backupDirectory(switches: DevelopmentSwitches([:])))
    }

    @Test("a package build has the switches")
    func aPackageBuildHasTheSwitches() { #expect(DevelopmentSwitches.compiledIn) }

    @Test("the environment is read in one place")
    func theEnvironmentIsReadInOnePlace() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources", isDirectory: true)
        var readers: [String] = []
        for case let url as URL in FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)! where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            if text.contains("processInfo.environment") || text.contains("getenv(") { readers.append(url.lastPathComponent) }
        }
        #expect(readers == ["DevelopmentSwitches.swift"])
    }
}
