import XCTest
import Foundation

/// Reads and records golden files under `platform/Tests/Golden/<topic>/`. A missing golden fails the test; run once with
/// `OPENCONNECTION_RECORD_GOLDEN=1` to write it.
enum GoldenFile {
    static var recording: Bool { ProcessInfo.processInfo.environment["OPENCONNECTION_RECORD_GOLDEN"] == "1" }

    private static func url(_ topic: String, _ name: String, file: String) -> URL {
        URL(fileURLWithPath: file).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Golden")
            .appendingPathComponent(topic).appendingPathComponent(name)
    }

    /// The committed bytes. When recording, `record` is written first and returned.
    static func data(_ topic: String, _ name: String, record: @autoclosure () -> Data, file: String = #filePath) throws -> Data {
        let location = url(topic, name, file: file)
        if recording {
            try FileManager.default.createDirectory(at: location.deletingLastPathComponent(), withIntermediateDirectories: true)
            try record().write(to: location, options: .atomic)
        }
        guard FileManager.default.fileExists(atPath: location.path) else {
            throw NSError(
                domain: "GoldenFile", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "missing golden \(topic)/\(name); record it with OPENCONNECTION_RECORD_GOLDEN=1"])
        }
        return try Data(contentsOf: location)
    }
}
