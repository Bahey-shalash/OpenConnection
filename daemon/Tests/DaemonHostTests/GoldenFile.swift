import Foundation
import XCTest

/// Golden files of this test target, kept in `Tests/Golden/<Topic>/` (outside the target folder, so SwiftPM ignores them).
/// Run the tests with `OPENCONNECTION_RECORD_GOLDEN=1` to write the golden the test passes; otherwise a missing golden fails.
enum GoldenFile {
    static var isRecording: Bool { ProcessInfo.processInfo.environment["OPENCONNECTION_RECORD_GOLDEN"] == "1" }

    /// `relativePath` is relative to `Tests/Golden`. The path is resolved from the calling file (`#filePath`).
    static func url(_ relativePath: String, file: StaticString = #filePath) -> URL {
        URL(fileURLWithPath: String(describing: file))
            .deletingLastPathComponent()  // Tests/DaemonHostTests
            .deletingLastPathComponent()  // Tests
            .appendingPathComponent("Golden")
            .appendingPathComponent(relativePath)
    }

    /// Returns the golden bytes. When recording, `recording` is written first and returned.
    static func load(_ relativePath: String, recording: Data? = nil, file: StaticString = #filePath, line: UInt = #line) throws -> Data {
        let location = url(relativePath, file: file)
        if isRecording, let recording {
            try FileManager.default.createDirectory(at: location.deletingLastPathComponent(), withIntermediateDirectories: true)
            try recording.write(to: location)
            return recording
        }
        guard FileManager.default.fileExists(atPath: location.path) else {
            XCTFail("Missing golden file Tests/Golden/\(relativePath); record it with OPENCONNECTION_RECORD_GOLDEN=1", file: file, line: line)
            return Data()
        }
        return try Data(contentsOf: location)
    }
}
