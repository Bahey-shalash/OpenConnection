import Foundation
import Testing

/// Pins the launchd job the app registers (invariants.md D56) and that the three Mach services (D57) agree across the files that name them.
struct LaunchdJobTests {
    private let machServices: Set<String> = [
        "local.openconnection.policy.provider", "local.openconnection.policy.agent", "local.openconnection.policy.lifecycle"
    ]

    /// Pins invariants.md D56: the job's label, program, arguments, the three Mach services (true each), the interactive process type, the
    /// restart-on-failure policy, the pace of restarts and the time to end.
    @Test("the launchd job has its label, program, arguments, three Mach services and restart policy")
    func launchdJobShape() throws {
        let job = try DeploymentFiles.plist("Config/local.openconnection.policy.plist")
        #expect(job["Label"] as? String == "local.openconnection.policy")
        #expect(job["BundleProgram"] as? String == "Contents/Library/LaunchServices/openconnection-daemon")
        #expect(
            job["ProgramArguments"] as? [String]
                == ["openconnection-daemon", "--settings", "/Library/Application Support/OpenConnection/settings.json"])
        let services = try #require(job["MachServices"] as? [String: Any])
        #expect(Set(services.keys) == machServices)
        #expect(services.values.allSatisfy { ($0 as? Bool) == true })
        #expect(job["ProcessType"] as? String == "Interactive")
        #expect(job["EnvironmentVariables"] as? [String: String] == ["MallocSpaceEfficient": "1"], "the service stays small after its start")
        #expect((job["KeepAlive"] as? [String: Any])?["SuccessfulExit"] as? Bool == false)
        #expect(job["ThrottleInterval"] as? Int == 2, "launchd's own 10 s would be the outage after a second crash")
        #expect(job["ExitTimeOut"] as? Int == 60)
    }

    /// Pins invariants.md D56: the app registers the job by the file name the generator writes, and the verifier checks the same arguments.
    @Test("the app registers the job by its file name and the verifier checks the same arguments")
    func appRegistersTheJobByItsFileNameAndTheVerifierAgrees() throws {
        let adapter = try DeploymentFiles.repository("deployment/Sources/DeploymentPlatform.swift")
        #expect(adapter.contains("SMAppService.daemon(plistName: ServiceNames.launchdPlistName)"))
        let names = try DeploymentFiles.repository("policy-wire/Sources/PolicyWire/ServiceNames.swift")
        #expect(names.contains(#"launchdPlistName = "local.openconnection.policy.plist""#))
        let verifier = try DeploymentFiles.repository("deployment/verify.py")
        let identities = try DeploymentFiles.json("identities.json")
        #expect((identities["paths"] as? [String: String])?["dataDirectory"] == "/Library/Application Support/OpenConnection")
        #expect((identities["launchd"] as? [String: String])?["plist"] == "local.openconnection.policy.plist")
        #expect(verifier.contains("DAEMON_SETTINGS_PATH = IDENTITIES['paths']['dataDirectory'] + '/settings.json'"))
        #expect(verifier.contains("DAEMON_SETTINGS_ARGUMENTS = ['--settings', DAEMON_SETTINGS_PATH]"))
        #expect(verifier.contains("LAUNCHD_JOB_PATH = 'Contents/Library/LaunchDaemons/' + IDENTITIES['launchd']['plist']"))
    }

    /// Pins invariants.md D57: the launchd job, the filter's and the Endpoint Security extension's Info.plists, and the app and the command line
    /// tool's source name the same three Mach services.
    @Test("the three Mach service names agree across the plists and the sources")
    func machServiceNamesAgreeAcrossFiles() throws {
        #expect(machServices.count == 3)
        #expect(
            try DeploymentFiles.plist("Config/FilterInfo.plist")["OpenConnectionPolicyServiceName"] as? String == "local.openconnection.policy.provider")
        #expect(
            try DeploymentFiles.plist("Config/EndpointSecurityInfo.plist")["OpenConnectionLifecycleServiceName"] as? String
                == "local.openconnection.policy.lifecycle")
        // The app and the command line tool take the agent's name from the one Swift declaration (CC-ARCH-03).
        let names = try DeploymentFiles.repository("policy-wire/Sources/PolicyWire/ServiceNames.swift")
        #expect(names.contains(#"agentMachService = "local.openconnection.policy.agent""#))
        #expect(names.contains(#"providerMachService = "local.openconnection.policy.provider""#))
        #expect(names.contains(#"lifecycleMachService = "local.openconnection.policy.lifecycle""#))
        #expect(
            try DeploymentFiles.repository("app/Sources/OpenConnectionKit/Models/ServiceConnection.swift")
                .contains("serviceName = ServiceNames.agentMachService"))
        #expect(
            try DeploymentFiles.repository("cli/Sources/OpenConnectionCLI/Environment.swift")
                .contains("options.serviceName = ServiceNames.agentMachService"))
    }
}
