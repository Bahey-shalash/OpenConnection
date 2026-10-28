import Foundation
import XCTest

/// Committed reference files under `service/Tests/Golden/<topic>/<name>`, outside the test target so SwiftPM ignores them.
/// A missing file fails the test. `OPENCONNECTION_RECORD_GOLDEN=1` writes the produced bytes instead (record mode).
enum GoldenFile {
    static var isRecording: Bool { ProcessInfo.processInfo.environment["OPENCONNECTION_RECORD_GOLDEN"] == "1" }

    static func url(_ topic: String, _ name: String) -> URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Golden").appendingPathComponent(topic).appendingPathComponent(name)
    }

    /// The committed bytes. In record mode `produce` is called and its bytes are written first.
    static func data(_ topic: String, _ name: String, record produce: () throws -> Data, file: StaticString = #filePath, line: UInt = #line) throws -> Data {
        let location = url(topic, name)
        if isRecording {
            let bytes = try produce()
            try FileManager.default.createDirectory(at: location.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: location)
            return bytes
        }
        guard FileManager.default.fileExists(atPath: location.path) else {
            XCTFail("Missing golden file \(topic)/\(name); run with OPENCONNECTION_RECORD_GOLDEN=1 to record it", file: file, line: line)
            throw CocoaError(.fileNoSuchFile)
        }
        return try Data(contentsOf: location)
    }

    /// Asserts that `produced` equals the committed bytes, for deterministic encodings. Records them in record mode.
    static func assertBytes(_ produced: Data, _ topic: String, _ name: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let committed = try data(topic, name, record: { produced }, file: file, line: line)
        XCTAssertEqual(
            String(decoding: produced, as: UTF8.self), String(decoding: committed, as: UTF8.self), "\(topic)/\(name) changed", file: file, line: line)
    }

    /// Both directions for a JSON payload whose encoder sorts keys: `value` encodes to the committed bytes, and the committed bytes
    /// decode to a value that encodes to the same bytes again. Returns the committed text for further assertions.
    @discardableResult
    static func assertCodable<T: Codable>(
        _ value: T, _ topic: String, _ name: String, encoder: JSONEncoder, decoder: JSONDecoder, file: StaticString = #filePath, line: UInt = #line
    ) throws -> String {
        let produced = try encoder.encode(value)
        try assertBytes(produced, topic, name, file: file, line: line)
        let committed = try data(topic, name, record: { produced }, file: file, line: line)
        let decoded = try decoder.decode(T.self, from: committed)
        XCTAssertEqual(try encoder.encode(decoded), committed, "\(topic)/\(name) does not decode to the same value", file: file, line: line)
        return String(decoding: committed, as: UTF8.self)
    }
}
