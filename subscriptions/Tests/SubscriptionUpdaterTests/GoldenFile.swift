import Foundation

/// Reads and records the committed golden files in `subscriptions/Tests/Golden/<topic>/`.
///
/// Files are written only when `OPENCONNECTION_RECORD_GOLDEN=1` is set; otherwise a missing golden fails the test.
enum GoldenFile {
    struct Missing: Error, CustomStringConvertible {
        let path: String
        var description: String { "golden file missing: \(path) (record with OPENCONNECTION_RECORD_GOLDEN=1)" }
    }

    static var isRecording: Bool { ProcessInfo.processInfo.environment["OPENCONNECTION_RECORD_GOLDEN"] == "1" }

    static func url(_ topic: String, _ name: String, file: String = #filePath) -> URL {
        URL(fileURLWithPath: file).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Golden").appendingPathComponent(topic).appendingPathComponent(name)
    }

    static func read(_ topic: String, _ name: String, file: String = #filePath) throws -> Data {
        let target = url(topic, name, file: file)
        guard FileManager.default.fileExists(atPath: target.path) else { throw Missing(path: target.path) }
        return try Data(contentsOf: target)
    }

    /// Test-only record path: does nothing unless recording.
    static func record(_ data: @autoclosure () throws -> Data, _ topic: String, _ name: String, file: String = #filePath) throws {
        guard isRecording else { return }
        let target = url(topic, name, file: file)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data().write(to: target)
    }
}
