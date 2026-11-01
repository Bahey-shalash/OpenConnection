import Foundation
import Testing

/// BUG-DEP-01: what `verify.py` records about itself must be true. It runs the built daemon once (`--validate-settings`), so it may not
/// claim that no executable was launched.
struct VerifyClaimsTests {
    private func verifier() throws -> String {
        try String(contentsOf: DeploymentFiles.deploymentRoot.appendingPathComponent("verify.py"), encoding: .utf8)
    }

    /// The recorded limitations, read from the module itself.
    private func limitations() throws -> [String] {
        let script = "import sys, json; sys.path.insert(0, sys.argv[1]); import verify; print(json.dumps(verify.LIMITATIONS))"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", "-c", script, DeploymentFiles.deploymentRoot.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String])
    }

    /// Pins BUG-DEP-01: the verifier runs the built daemon, so the recorded limitations name that run and none says nothing was launched.
    @Test("the recorded limitations name the daemon run and do not claim nothing was launched")
    func limitationsDoNotClaimNoExecutableWasLaunched() throws {
        let source = try verifier()
        #expect(source.contains("'--validate-settings'"), "the run this test is about")
        let recorded = try limitations()
        #expect(!recorded.contains { $0.contains("No executable was launched") }, "\(recorded)")
        #expect(recorded.contains { $0.contains("--validate-settings") && $0.contains("daemon") }, "\(recorded)")
        #expect(recorded.contains { $0.contains("No other executable was launched") }, "\(recorded)")
    }

    /// Pins BUG-DEP-01: the docstring and the README state the one allowed execution too.
    @Test("the docstring and the README state the one allowed execution")
    func docstringAndReadmeStateTheOneExecution() throws {
        let source = try verifier()
        #expect(source.contains("It does run\nthe built daemon once, with --validate-settings"))
        #expect(!source.contains("without running them"))
        let readme = try String(contentsOf: DeploymentFiles.deploymentRoot.appendingPathComponent("README.md"), encoding: .utf8)
        #expect(!readme.contains("or executable launched by this verification"), "the README overstates what the verifier did not run")
        #expect(readme.contains("except the built daemon"))
    }
}
