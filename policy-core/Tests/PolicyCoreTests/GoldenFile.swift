import Foundation
import XCTest

/// Golden files of the persisted formats, kept in `clone/Tests/Golden/<Topic>/` (outside the test target, so SwiftPM
/// does not bundle them). A golden is written only when `OPENCONNECTION_RECORD_GOLDEN=1` is set; otherwise a missing
/// golden fails the test. Re-record only on purpose: a changed golden means installed systems hold the old bytes.
enum GoldenFile {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Golden")
    static var isRecording: Bool { ProcessInfo.processInfo.environment["OPENCONNECTION_RECORD_GOLDEN"] == "1" }

    struct Missing: Error, CustomStringConvertible {
        let path: String
        var description: String { "golden file \(path) is missing; run once with OPENCONNECTION_RECORD_GOLDEN=1 to write it" }
    }

    static func url(_ topic: String, _ name: String) -> URL { root.appendingPathComponent(topic).appendingPathComponent(name) }

    /// The committed bytes of a golden. In record mode `record` produces them first; otherwise it is never called.
    static func read(_ topic: String, _ name: String, record: () throws -> Data) throws -> Data {
        let url = url(topic, name)
        if isRecording {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try record().write(to: url)
        }
        guard FileManager.default.fileExists(atPath: url.path) else { throw Missing(path: url.path) }
        return try Data(contentsOf: url)
    }

    /// A committed input file (hand-written, never recorded).
    static func input(_ topic: String, _ name: String) throws -> Data {
        let url = url(topic, name)
        guard FileManager.default.fileExists(atPath: url.path) else { throw Missing(path: url.path) }
        return try Data(contentsOf: url)
    }

    /// Asserts that `actual` equals the golden byte for byte (recording it first in record mode).
    static func assertMatches(_ actual: Data, _ topic: String, _ name: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let expected = try read(topic, name) { actual }
        guard expected != actual else { return }
        let left = String(decoding: expected, as: UTF8.self).components(separatedBy: "\n")
        let right = String(decoding: actual, as: UTF8.self).components(separatedBy: "\n")
        let index = zip(left, right).enumerated().first { $0.element.0 != $0.element.1 }?.offset ?? min(left.count, right.count)
        let golden = index < left.count ? left[index] : "<end of file>"
        let produced = index < right.count ? right[index] : "<end of file>"
        XCTFail("\(topic)/\(name) differs at line \(index + 1)\n  golden:   \(golden)\n  produced: \(produced)", file: file, line: line)
    }

    /// Sorted-key, pretty-printed JSON with ISO 8601 dates and a final newline: the layout the goldens of model values use.
    static func json<T: Encodable>(_ value: T, dates: JSONEncoder.DateEncodingStrategy = .iso8601) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = dates
        return try encoder.encode(value) + Data("\n".utf8)
    }
}
