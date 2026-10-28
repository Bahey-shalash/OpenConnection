import Foundation
import XCTest

/// Reads the files this package pins. `Config/` and `project.json` come from `generate.py --output-directory`, run once per test run
/// into a temporary folder, so the tests never depend on the git-ignored copies in this checkout and never write into it. The installer
/// is not run. Sources of the other packages are read as text for names they must agree with.
enum GoldenFile {
    /// `deployment/`, found from this file (Tests/DNSSettingsConversionTests/GoldenFile.swift).
    static let deploymentRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    /// The repository root, the parent of `deployment/`.
    static let repositoryRoot = deploymentRoot.deletingLastPathComponent()

    static func data(_ relativePath: String, under root: URL, file: StaticString = #filePath, line: UInt = #line) throws -> Data {
        let url = root.appendingPathComponent(relativePath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            XCTFail("Missing \(relativePath)", file: file, line: line)
            throw CocoaError(.fileNoSuchFile)
        }
        return try Data(contentsOf: url)
    }

    /// The build number in the form `build.py` passes (`build_number_from`: whole minutes since the Unix epoch; this is 2026-10-28 18:55 in
    /// Zurich). It is above 20261028, the first integer of the dotted `YYYYMMDD.HHMM` form that was installed before.
    static let buildNumber = "29886835"
    /// The team the development generation is given.
    static let developmentTeam = "ABCDE12345"

    /// How a generation was run: `development` as `build.py --development` does, `developerID` with no team, so the template carries
    /// the placeholder.
    enum Signing: String {
        case development
        case developerID = "developer-id"
    }

    /// One fixed folder, replaced on every run, so runs leave nothing behind.
    private static let generatedRoot = FileManager.default.temporaryDirectory.appendingPathComponent("openconnection-deployment-tests")
    private static let lock = NSLock()
    private static var generated: [Signing: Result<URL, Error>] = [:]

    /// The folder `generate.py --output-directory` wrote for `signing`, generated on first use.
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

    /// A file under `deployment/`, relative to it (for example `install-local.sh`). `Config/` and `project.json` are read from the
    /// development generation.
    static func deployment(_ relativePath: String, file: StaticString = #filePath, line: UInt = #line) throws -> Data {
        try deployment(relativePath, signing: .development, file: file, line: line)
    }

    static func deployment(_ relativePath: String, signing: Signing, file: StaticString = #filePath, line: UInt = #line) throws -> Data {
        let isGenerated = relativePath.hasPrefix("Config/") || relativePath == "project.json"
        return try data(relativePath, under: isGenerated ? try generatedDirectory(signing) : deploymentRoot, file: file, line: line)
    }

    /// A file under the repository root, relative to it (for example `app/Sources/...`).
    static func repository(_ relativePath: String, file: StaticString = #filePath, line: UInt = #line) throws -> String {
        String(decoding: try data(relativePath, under: repositoryRoot, file: file, line: line), as: UTF8.self)
    }

    static func plist(
        _ relativePath: String, signing: Signing = .development, file: StaticString = #filePath, line: UInt = #line
    ) throws -> [String: Any] {
        let data = try deployment(relativePath, signing: signing, file: file, line: line)
        let object = try PropertyListSerialization.propertyList(from: data, format: nil)
        return try XCTUnwrap(object as? [String: Any], relativePath, file: file, line: line)
    }

    static func json(
        _ relativePath: String, signing: Signing = .development, file: StaticString = #filePath, line: UInt = #line
    ) throws -> [String: Any] {
        let object = try JSONSerialization.jsonObject(with: try deployment(relativePath, signing: signing, file: file, line: line))
        return try XCTUnwrap(object as? [String: Any], relativePath, file: file, line: line)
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
