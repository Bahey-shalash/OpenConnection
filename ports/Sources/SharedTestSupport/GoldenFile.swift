import Foundation
import Testing

/// Committed reference files under `<package>/Tests/Golden/<topic>/<name>`, outside the test targets so SwiftPM ignores them.
///
/// A missing file fails the test. `OPENCONNECTION_RECORD_GOLDEN=1` writes the produced bytes instead (record mode).
///
/// The folder is found from the file of the call: `Tests/<Target>/<File>.swift` reads `Tests/Golden`. Every function takes the
/// caller's `filePath` and `sourceLocation` as defaulted parameters, so a suite's own helper that wraps one of them must pass
/// both on, and a failure is reported at the line of the test that asked.
public enum GoldenFile {
    /// The committed file is not there.
    public struct Missing: Error, CustomStringConvertible {
        public let path: String
        public var description: String { "golden file missing: \(path) (record with OPENCONNECTION_RECORD_GOLDEN=1)" }
    }

    public static var isRecording: Bool { ProcessInfo.processInfo.environment["OPENCONNECTION_RECORD_GOLDEN"] == "1" }

    public static func url(_ topic: String, _ name: String, filePath: String = #filePath) -> URL {
        URL(fileURLWithPath: filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Golden").appendingPathComponent(topic).appendingPathComponent(name)
    }

    /// The committed bytes. A missing file is recorded as an issue at the caller and thrown.
    public static func read(
        _ topic: String, _ name: String, filePath: String = #filePath, sourceLocation: SourceLocation = #_sourceLocation
    ) throws -> Data {
        let target = url(topic, name, filePath: filePath)
        guard FileManager.default.fileExists(atPath: target.path) else {
            let missing = Missing(path: target.path)
            Issue.record(missing, sourceLocation: sourceLocation)
            throw missing
        }
        return try Data(contentsOf: target)
    }

    /// Record mode only: writes `data`, and does nothing otherwise.
    public static func record(_ data: @autoclosure () throws -> Data, _ topic: String, _ name: String, filePath: String = #filePath) throws {
        guard isRecording else { return }
        let target = url(topic, name, filePath: filePath)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data().write(to: target)
    }

    /// The committed bytes; in record mode `produce` is called and its bytes are written first.
    public static func data(
        _ topic: String, _ name: String, record produce: () throws -> Data, filePath: String = #filePath,
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws -> Data {
        if isRecording {
            let bytes = try produce()
            try record(bytes, topic, name, filePath: filePath)
            return bytes
        }
        return try read(topic, name, filePath: filePath, sourceLocation: sourceLocation)
    }

    /// Expects `produced` to equal the committed bytes, for deterministic encodings. Records them in record mode.
    public static func expectBytes(
        _ produced: Data, _ topic: String, _ name: String, filePath: String = #filePath, sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        let committed = try data(topic, name, record: { produced }, filePath: filePath, sourceLocation: sourceLocation)
        #expect(
            String(decoding: produced, as: UTF8.self) == String(decoding: committed, as: UTF8.self), "\(topic)/\(name) changed",
            sourceLocation: sourceLocation)
    }

    /// Both directions for a JSON payload whose encoder sorts keys: `value` encodes to the committed bytes, and the committed bytes
    /// decode to a value that encodes to the same bytes again. Returns the committed text for further expectations.
    @discardableResult
    public static func expectCodable<T: Codable>(
        _ value: T, _ topic: String, _ name: String, encoder: JSONEncoder, decoder: JSONDecoder, filePath: String = #filePath,
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws -> String {
        let produced = try encoder.encode(value)
        try expectBytes(produced, topic, name, filePath: filePath, sourceLocation: sourceLocation)
        let committed = try data(topic, name, record: { produced }, filePath: filePath, sourceLocation: sourceLocation)
        let decoded = try decoder.decode(T.self, from: committed)
        #expect(try encoder.encode(decoded) == committed, "\(topic)/\(name) does not decode to the same value", sourceLocation: sourceLocation)
        return String(decoding: committed, as: UTF8.self)
    }
}
