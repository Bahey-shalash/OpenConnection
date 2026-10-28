import Foundation
import XCTest

/// Pins the launchd job the app registers (invariants.md D56) and that the three Mach services (D57) agree across the files that name them.
final class LaunchdJobTests: XCTestCase {
    private let machServices: Set<String> = [
        "local.openconnection.policy.provider", "local.openconnection.policy.agent", "local.openconnection.policy.lifecycle"
    ]

    /// Pins invariants.md D56: the job's label, program, arguments, the three Mach services (true each), the interactive process type and
    /// the restart-on-failure policy.
    func testLaunchdJobShape() throws {
        let job = try GoldenFile.plist("Config/local.openconnection.policy.plist")
        XCTAssertEqual(job["Label"] as? String, "local.openconnection.policy")
        XCTAssertEqual(job["BundleProgram"] as? String, "Contents/Library/LaunchServices/openconnection-daemon")
        XCTAssertEqual(
            job["ProgramArguments"] as? [String],
            ["openconnection-daemon", "--settings", "/Library/Application Support/OpenConnection/settings.json"])
        let services = try XCTUnwrap(job["MachServices"] as? [String: Any])
        XCTAssertEqual(Set(services.keys), machServices)
        XCTAssertTrue(services.values.allSatisfy { ($0 as? Bool) == true })
        XCTAssertEqual(job["ProcessType"] as? String, "Interactive")
        XCTAssertEqual((job["KeepAlive"] as? [String: Any])?["SuccessfulExit"] as? Bool, false)
    }

    /// Pins invariants.md D56: the app registers the job by the file name the generator writes, and the verifier checks the same arguments.
    func testAppRegistersTheJobByItsFileNameAndTheVerifierAgrees() throws {
        let controller = try GoldenFile.repository("deployment/Sources/DeploymentController.swift")
        XCTAssertTrue(controller.contains(#"SMAppService.daemon(plistName: "local.openconnection.policy.plist")"#))
        let verifier = try GoldenFile.repository("deployment/verify.py")
        XCTAssertTrue(verifier.contains("DAEMON_SETTINGS_ARGUMENTS = ['--settings', '/Library/Application Support/OpenConnection/settings.json']"))
        XCTAssertTrue(verifier.contains("LAUNCHD_JOB_PATH = 'Contents/Library/LaunchDaemons/local.openconnection.policy.plist'"))
    }

    /// Pins invariants.md D57: the launchd job, the filter's and the Endpoint Security extension's Info.plists, and the app and the command line
    /// tool's source name the same three Mach services.
    func testMachServiceNamesAgreeAcrossFiles() throws {
        XCTAssertEqual(machServices.count, 3)
        XCTAssertEqual(try GoldenFile.plist("Config/FilterInfo.plist")["OpenConnectionPolicyServiceName"] as? String, "local.openconnection.policy.provider")
        XCTAssertEqual(
            try GoldenFile.plist("Config/EndpointSecurityInfo.plist")["OpenConnectionLifecycleServiceName"] as? String,
            "local.openconnection.policy.lifecycle")
        XCTAssertTrue(
            try GoldenFile.repository("app/Sources/OpenConnectionKit/Models/ServiceConnection.swift").contains(
                #"serviceName = "local.openconnection.policy.agent""#))
        XCTAssertTrue(
            try GoldenFile.repository("cli/Sources/OpenConnectionCLI/Environment.swift").contains(
                #"options.serviceName = "local.openconnection.policy.agent""#))
    }
}
