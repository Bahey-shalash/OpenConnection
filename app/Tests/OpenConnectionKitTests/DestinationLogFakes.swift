@testable import OpenConnectionKit

extension DestinationLog {
    /// Reads a file written by `csv`. Rows that do not parse are skipped.
    static func parse(_ text: String) -> [DestinationRecord] { parseStrict(text) ?? [] }
}
