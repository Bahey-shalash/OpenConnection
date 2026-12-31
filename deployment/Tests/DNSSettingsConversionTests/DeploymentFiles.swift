import Foundation
import Testing

/// Reads the files this package pins. `Config/` and `project.json` come from `generate.py --output-directory`, run once per test run
/// into a temporary folder, so the tests never depend on the git-ignored copies in this checkout and never write into it. No
/// script but the generator is run. Sources of the other packages are read as text for names they must agree with.
enum DeploymentFiles {
    /// `deployment/`, found from this file (Tests/DNSSettingsConversionTests/DeploymentFiles.swift).
    static let deploymentRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    /// The repository root, the parent of `deployment/`.
    static let repositoryRoot = deploymentRoot.deletingLastPathComponent()

    static func data(_ relativePath: String, under root: URL, sourceLocation: SourceLocation = #_sourceLocation) throws -> Data {
        let url = root.appendingPathComponent(relativePath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            Issue.record("Missing \(relativePath)", sourceLocation: sourceLocation)
            throw CocoaError(.fileNoSuchFile)
        }
        return try Data(contentsOf: url)
    }

    /// The build number in the form `build.py` passes (`build_number_from`: whole minutes since the Unix epoch; this is 2026-10-28 18:55 in
    /// Zurich). It is above 20261028, the first integer of a dotted `YYYYMMDD.HHMM` build number, which a build may replace.
    static let buildNumber = "29886835"
    /// The team the development generation is given.
    static let developmentTeam = "ABCDE12345"

    /// How a generation was run: `development` as `build.py --development` does, `developerID` with no team.
    enum Signing: String, Sendable, CustomTestStringConvertible {
        case development
        case developerID = "developer-id"

        var testDescription: String { rawValue }
    }

    /// One fixed folder, replaced on every run, so runs leave nothing behind.
    private static let generatedRoot = FileManager.default.temporaryDirectory.appendingPathComponent("openconnection-deployment-tests")
    private static let lock = NSLock()
    private static var generated: [Signing: Result<URL, Error>] = [:]

    /// The folder `generate.py --output-directory` wrote for `signing`, generated on first use. The lock makes tests that run in parallel
    /// wait for the one generation instead of racing to replace the folder.
    static func generatedDirectory(_ signing: Signing) throws -> URL {
        lock.lock()
        defer { lock.unlock() }
        if let result = generated[signing] { return try result.get() }
        let result = Result { try generate(signing) }
        generated[signing] = result
        return try result.get()
    }

    private static func generate(_ signing: Signing) throws -> URL {
        let output = generatedRoot.appendingPathComponent(signing.rawValue)
        try? FileManager.default.removeItem(at: output)
        var arguments = ["python3", "-I", deploymentRoot.appendingPathComponent("generate.py").path, "--output-directory", output.path]
        arguments += ["--build-number", buildNumber, "--signing", signing.rawValue]
        if signing == .development { arguments += ["--team", developmentTeam] }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "generate.py", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: arguments.joined(separator: " ")])
        }
        return output
    }

    /// A file under `deployment/`, relative to it (for example `uninstall-local.sh`). `Config/` and `project.json` are read from the
    /// development generation.
    static func deployment(_ relativePath: String, sourceLocation: SourceLocation = #_sourceLocation) throws -> Data {
        try deployment(relativePath, signing: .development, sourceLocation: sourceLocation)
    }

    static func deployment(_ relativePath: String, signing: Signing, sourceLocation: SourceLocation = #_sourceLocation) throws -> Data {
        let isGenerated = relativePath.hasPrefix("Config/") || relativePath == "project.json"
        return try data(relativePath, under: isGenerated ? try generatedDirectory(signing) : deploymentRoot, sourceLocation: sourceLocation)
    }

    /// A file under `deployment/` as text.
    static func deploymentText(_ relativePath: String, sourceLocation: SourceLocation = #_sourceLocation) throws -> String {
        String(decoding: try deployment(relativePath, sourceLocation: sourceLocation), as: UTF8.self)
    }

    /// A file under the repository root, relative to it (for example `app/Sources/...`).
    static func repository(_ relativePath: String, sourceLocation: SourceLocation = #_sourceLocation) throws -> String {
        String(decoding: try data(relativePath, under: repositoryRoot, sourceLocation: sourceLocation), as: UTF8.self)
    }

    static func plist(_ relativePath: String, signing: Signing = .development, sourceLocation: SourceLocation = #_sourceLocation) throws -> [String: Any] {
        let data = try deployment(relativePath, signing: signing, sourceLocation: sourceLocation)
        let object = try PropertyListSerialization.propertyList(from: data, format: nil)
        return try #require(object as? [String: Any], "\(relativePath)", sourceLocation: sourceLocation)
    }

    static func json(_ relativePath: String, signing: Signing = .development, sourceLocation: SourceLocation = #_sourceLocation) throws -> [String: Any] {
        let object = try JSONSerialization.jsonObject(with: try deployment(relativePath, signing: signing, sourceLocation: sourceLocation))
        return try #require(object as? [String: Any], "\(relativePath)", sourceLocation: sourceLocation)
    }

    /// What `body` prints, run by python3 with this package's scripts importable. A failure of the script fails the test.
    static func python(_ body: String, sourceLocation: SourceLocation = #_sourceLocation) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        // -B: no __pycache__ next to the scripts.
        process.arguments = ["python3", "-B", "-c", "import sys, json; sys.path.insert(0, sys.argv[1])\n" + body, deploymentRoot.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0, sourceLocation: sourceLocation)
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Every match of the first capture group of `pattern` in `text`.
    static func captures(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            Range(match.range(at: 1), in: text).map { String(text[$0]) }
        }
    }
}
