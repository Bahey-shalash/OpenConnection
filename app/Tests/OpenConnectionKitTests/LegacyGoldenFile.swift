import Foundation
import XCTest

/// The XCTest copy of `GoldenFile` (`SharedTestSupport`), for the suites that are not converted yet. A converted suite uses the shared one,
/// which reports a failure at the line of the test. Delete this file with the last XCTest suite that names it.
///
/// Committed sample files under `Tests/Golden/<Topic>/`. Read relative to this source file, so SwiftPM never copies them.
/// With `OPENCONNECTION_RECORD_GOLDEN=1` a check writes the file instead of comparing; without it a missing file fails.
enum LegacyGoldenFile {
    struct Missing: Error, CustomStringConvertible { let description: String }

    static var isRecording: Bool { ProcessInfo.processInfo.environment["OPENCONNECTION_RECORD_GOLDEN"] == "1" }

    static func url(_ topic: String, _ name: String, from file: StaticString = #filePath) -> URL {
        URL(fileURLWithPath: "\(file)").deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Golden")
            .appendingPathComponent(topic).appendingPathComponent(name)
    }

    /// The committed bytes. Fails the test when the file is missing.
    static func read(_ topic: String, _ name: String, from file: StaticString = #filePath) throws -> Data {
        let target = url(topic, name, from: file)
        guard FileManager.default.fileExists(atPath: target.path) else {
            throw Missing(description: "Golden file \(topic)/\(name) is missing. Record it with OPENCONNECTION_RECORD_GOLDEN=1.")
        }
        return try Data(contentsOf: target)
    }

    /// Compares `data` with the committed file byte for byte, or writes the file when recording.
    static func assertMatches(
        _ data: Data, _ topic: String, _ name: String, from file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let target = url(topic, name, from: file)
        if isRecording {
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: target)
            return
        }
        guard let expected = try? Data(contentsOf: target) else {
            XCTFail("Golden file \(topic)/\(name) is missing. Record it with OPENCONNECTION_RECORD_GOLDEN=1.", line: line)
            return
        }
        XCTAssertEqual(
            String(decoding: data, as: UTF8.self), String(decoding: expected, as: UTF8.self), "\(topic)/\(name) differs from the committed file",
            line: line)
    }
}
