import Foundation

/// The layout the goldens of model values use: sorted-key, pretty-printed JSON with ISO 8601 dates and a final newline.
enum GoldenJSON {
    static func data<T: Encodable>(_ value: T, dates: JSONEncoder.DateEncodingStrategy = .iso8601) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = dates
        return try encoder.encode(value) + Data("\n".utf8)
    }
}
