import Foundation
import XCTest

/// The build number (invariants.md D59, K37, BUG-DEP-02, BUG-UPD-04): `generate.py` owns the format (one integer), `build.py` takes the
/// number from it, and the generator refuses everything the updater cannot read. The updater's side is `BundleInfoVersionTests`.
final class BuildNumberTests: XCTestCase {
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
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("openconnection-buildnumber-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: output) }
        let script = GoldenFile.deploymentRoot.appendingPathComponent("generate.py").path
        return try python(["-I", script, "--output-directory", output.path, "--build-number", buildNumber])
    }

    /// Pins BUG-DEP-02: the generator refuses a build number the updater cannot read (dotted, signed, zero, padded, empty, too large) and
    /// accepts one integer up to the largest 32-bit value.
    func testGeneratorAcceptsOnlyOneInteger() throws {
        for value in ["1", "29886835", "2147483647"] {
            let result = try generate(buildNumber: value)
            XCTAssertEqual(result.status, 0, "\(value): \(result.output)")
        }
        for value in ["20261028.1855", "1.2", "1.2.3", "0", "007", "-5", "+5", "", " 7", "2147483648", "99999999999999999999", "1e3", "٣"] {
            let result = try generate(buildNumber: value)
            XCTAssertEqual(result.status, 2, "\(value.debugDescription) was accepted: \(result.output)")
            XCTAssertTrue(result.output.contains("--build-number must be one integer"), result.output)
        }
    }

    /// Pins BUG-DEP-02: the number `build.py` passes is `build_number_from(now)`, whole minutes since the Unix epoch. It is valid for the
    /// generator, grows by one per minute, and is above the first integer of every dotted build installed before. Compared as macOS compares
    /// versions (integer by integer), it is greater than the installed `20261028.1855`.
    func testBuildPyNumberIsValidAndGreaterThanTheInstalledBuild() throws {
        let script = """
            import sys, datetime
            sys.path.insert(0, sys.argv[1])
            import generate
            zurich = datetime.timezone(datetime.timedelta(hours=1))
            first = generate.build_number_from(datetime.datetime(2026, 10, 28, 18, 55, tzinfo=zurich))
            next_minute = generate.build_number_from(datetime.datetime(2026, 10, 28, 18, 56, tzinfo=zurich))
            print(first, next_minute, generate.is_valid_build_number(first), generate.is_valid_build_number(next_minute))
            """
        let result = try python(["-c", script, GoldenFile.deploymentRoot.path])
        XCTAssertEqual(result.status, 0, result.output)
        let parts = result.output.split(separator: " ").map(String.init)
        XCTAssertEqual(parts.count, 4, result.output)
        let first = try XCTUnwrap(Int(parts[0]))
        let next = try XCTUnwrap(Int(parts[1]))
        XCTAssertEqual(next, first + 1)
        XCTAssertEqual(parts[2], "True")
        XCTAssertEqual(parts[3].trimmingCharacters(in: .whitespacesAndNewlines), "True")
        // macOS compares "20261028.1855" as [20261028, 1855] and the new value as [first]: the first integer decides.
        XCTAssertGreaterThan(first, 20_261_028)
        XCTAssertEqual(String(first), GoldenFile.buildNumber, "GoldenFile.buildNumber is this build's number for 2026-10-28 18:55 in Zurich")
    }

    /// Pins BUG-DEP-02: `build.py` takes its number from the generator's definition and writes no dotted stamp.
    func testBuildPyUsesTheGeneratorsDefinition() throws {
        let build = try String(contentsOf: GoldenFile.deploymentRoot.appendingPathComponent("build.py"), encoding: .utf8)
        XCTAssertTrue(build.contains("from generate import build_number_from"))
        XCTAssertTrue(build.contains("build_number=build_number_from(now)"))
        XCTAssertTrue(build.contains("'--build-number',build_number]"))
        XCTAssertFalse(build.contains("stamp[:8]+'.'"), "the dotted YYYYMMDD.HHMM form is gone")
    }
}
