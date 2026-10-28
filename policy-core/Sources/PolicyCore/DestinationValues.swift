import Foundation

extension Destination {
    /// The logical OR list of this endpoint: `values` when present, otherwise the single `value`.
    /// For `.ip` these are address, range or CIDR specifications; for `.host` and `.domain` they are names.
    public var allValues: [String] { values ?? value.map { [$0] } ?? [] }
}
