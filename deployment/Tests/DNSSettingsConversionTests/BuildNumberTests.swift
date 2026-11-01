import Foundation
import SharedTestSupport
import Testing

/// The build number (invariants.md D59, K37, BUG-DEP-02, BUG-UPD-04): `generate.py` owns the format (one integer), `build.py` takes the
/// number from it, and the generator refuses everything the updater cannot read. The updater's side is `BundleInfoVersionTests`.
struct BuildNumberTests {
    private let scratch = ScratchFolder("deployment-build-number")

    private func python(_ arguments: [String]) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3"] + arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    /// Runs `generate.py --output-directory` with `--build-number value` and returns the exit status and what it printed.
    private func generate(buildNumber: String) throws -> (status: Int32, output: String) {
        let output = try scratch.directory().appendingPathComponent("generated")
        let script = DeploymentFiles.deploymentRoot.appendingPathComponent("generate.py").path
        return try python(["-I", script, "--output-directory", output.path, "--build-number", buildNumber])
    }

    /// Pins BUG-DEP-02: the generator accepts one integer up to the largest 32-bit value.
    @Test("the generator accepts one integer up to the largest 32-bit value", arguments: ["1", "29886835", "2147483647"])
    func generatorAcceptsOneInteger(value: String) throws {
        let result = try generate(buildNumber: value)
        #expect(result.status == 0, "\(value): \(result.output)")
    }

    /// Pins BUG-DEP-02: the generator refuses a build number the updater cannot read (dotted, signed, zero, padded, empty, too large).
    @Test(
        "the generator refuses a build number that is not one integer in range",
        arguments: [
            "20261028.1855", "1.2", "1.2.3", "0", "007", "-5", "+5", "", " 7", "2147483648", "99999999999999999999", "1e3", "٣"
        ])
    func generatorRefusesOtherBuildNumbers(value: String) throws {
        let result = try generate(buildNumber: value)
        #expect(result.status == 2, "\(value.debugDescription) was accepted: \(result.output)")
        #expect(result.output.contains("--build-number must be one integer"), "\(result.output)")
    }

    /// Pins BUG-DEP-02: the number `build.py` passes is `build_number_from(now)`, whole minutes since the Unix epoch. It is valid for the
    /// generator, grows by one per minute, and is above the first integer of every dotted build installed before. Compared as macOS compares
    /// versions (integer by integer), it is greater than the installed `20261028.1855`.
    @Test("the number build.py passes is valid, grows each minute and is above the installed dotted build")
    func buildPyNumberIsValidAndGreaterThanTheInstalledBuild() throws {
        let script = """
            import sys, datetime
            sys.path.insert(0, sys.argv[1])
            import generate
            zurich = datetime.timezone(datetime.timedelta(hours=1))
            first = generate.build_number_from(datetime.datetime(2026, 10, 28, 18, 55, tzinfo=zurich))
            next_minute = generate.build_number_from(datetime.datetime(2026, 10, 28, 18, 56, tzinfo=zurich))
            print(first, next_minute, generate.is_valid_build_number(first), generate.is_valid_build_number(next_minute))
            """
        let result = try python(["-c", script, DeploymentFiles.deploymentRoot.path])
        #expect(result.status == 0, "\(result.output)")
        let parts = result.output.split(separator: " ").map(String.init)
        #expect(parts.count == 4, "\(result.output)")
        let first = try #require(Int(parts[0]))
        let next = try #require(Int(parts[1]))
        #expect(next == first + 1)
        #expect(parts[2] == "True")
        #expect(parts[3].trimmingCharacters(in: .whitespacesAndNewlines) == "True")
        // macOS compares "20261028.1855" as [20261028, 1855] and the new value as [first]: the first integer decides.
        #expect(first > 20_261_028)
        #expect(String(first) == DeploymentFiles.buildNumber, "DeploymentFiles.buildNumber is this build's number for 2026-10-28 18:55 in Zurich")
    }

    /// Pins BUG-DEP-02: `build.py` takes its number from the generator's definition and writes no dotted stamp.
    @Test("build.py takes its number from the generator's definition and writes no dotted stamp")
    func buildPyUsesTheGeneratorsDefinition() throws {
        let build = try String(contentsOf: DeploymentFiles.deploymentRoot.appendingPathComponent("build.py"), encoding: .utf8)
        #expect(build.contains("from generate import build_number_from"))
        #expect(build.contains("build_number=build_number_from(now)"))
        #expect(build.contains("'--build-number',build_number]"))
        #expect(!build.contains("stamp[:8]+'.'"), "the dotted YYYYMMDD.HHMM form is gone")
    }
}
