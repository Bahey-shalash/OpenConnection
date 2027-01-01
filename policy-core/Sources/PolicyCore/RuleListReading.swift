/// What a list view asks of a rule without making it.
extension RuleList {
    /// What a packed entry says. It blocks, and names no program.
    public struct PackedEntry: Sendable {
        public let kind: DestinationKind
        public let value: String
        public let enabled: Bool?
        public let groupID: String
    }
    /// Nil for a rule that is kept whole.
    public func packedEntry(at position: Int) -> PackedEntry? {
        let place = place(of: position)
        guard case .entries(let entries) = segments[place.segment] else { return nil }
        return PackedEntry(
            kind: entries.kind(at: place.offset).destination, value: entries.value(at: place.offset),
            enabled: entries.position(at: place.offset).enabled, groupID: entries.groupID)
    }
    /// `self[position].id`, for a list view that needs every ID and few rules.
    public func id(at position: Int) -> String {
        let place = place(of: position)
        return switch segments[place.segment] {
        case .rules(let rules): rules[place.offset].id
        case .entries(let entries): entries.id(at: place.offset)
        }
    }
}
