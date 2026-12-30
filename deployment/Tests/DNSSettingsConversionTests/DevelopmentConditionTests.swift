import Foundation
import Testing

/// The app's developer switches and its demonstration content are compiled under `OPENCONNECTION_DEVELOPMENT`. These pin which builds have it.
struct DevelopmentConditionTests {
    private let condition = "OPENCONNECTION_DEVELOPMENT"

    private func settings(_ signing: DeploymentFiles.Signing) throws -> (base: [String: Any], debug: [String: Any], release: [String: Any]) {
        let spec = try DeploymentFiles.json("project.json", signing: signing)
        let settings = try #require(spec["settings"] as? [String: Any])
        let configurations = try #require(settings["configs"] as? [String: [String: Any]])
        return (try #require(settings["base"] as? [String: Any]), try #require(configurations["Debug"]), try #require(configurations["Release"]))
    }
    private func conditions(_ settings: [String: Any]) -> [String] {
        (settings["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] as? String)?.split(separator: " ").map(String.init) ?? []
    }

    @Test("a distribution project sets the development condition for Debug only")
    func aDistributionProjectSetsTheConditionForDebugOnly() throws {
        let project = try settings(.developerID)
        #expect(conditions(project.debug).contains(condition))
        #expect(conditions(project.debug).contains("DEBUG"))
        #expect(!conditions(project.release).contains(condition))
        #expect(!conditions(project.base).contains(condition))
        let spec = try DeploymentFiles.json("project.json", signing: .developerID)
        let targets = try #require(spec["targets"] as? [String: Any])
        let text = String(decoding: try JSONSerialization.data(withJSONObject: targets), as: UTF8.self)
        #expect(!text.contains(condition) && !text.contains("SWIFT_ACTIVE_COMPILATION_CONDITIONS"), "no target sets it on its own")
    }

    @Test("a development-signed project sets it for Release too, as the test machine's builds need")
    func aDevelopmentProjectSetsTheConditionForRelease() throws {
        let project = try settings(.development)
        #expect(conditions(project.debug).contains(condition))
        #expect(conditions(project.release).contains(condition))
    }

    @Test("build.py signs a distribution build as developer-id, which the release script uses")
    func theReleaseIsGeneratedAsDistribution() throws {
        #expect(try DeploymentFiles.deploymentText("build.py").contains("['--signing','developer-id'] if a.signed else []"))
        #expect(try DeploymentFiles.deploymentText("release.py").contains("'--signed', '--configuration', 'Release'"))
    }
}
