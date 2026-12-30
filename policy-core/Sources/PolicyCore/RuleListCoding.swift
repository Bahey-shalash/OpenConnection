import Foundation

/// How a list of rules is written: as the array of rules it always was, which every version reads, or, for a reader that is known to
/// understand it, with long blocklists as one text each. 150,000 names are 3 MB that way and not 25.
///
/// The compact form is `{"parts": [{"rules": [...]}, {"group": "ads", "entries": "..."}]}`. `entries` has one word for each entry: only the
/// name for a domain that is on under the ID a list gives it, and otherwise `[=+-][dhic]value`, with `,` and the ID behind it when that is
/// another one. A reader takes both forms, and checks an entry like any other rule.
extension RuleList: Codable {
    /// Set to true in an encoder's `userInfo` to write the compact form.
    public static let compactForm = CodingUserInfoKey(rawValue: "PolicyCore.RuleList.compact")!

    private struct Part: Codable {
        var rules: [Rule]?
        var group: String?
        var entries: String?
    }
    private enum Key: String, CodingKey { case parts }

    public func encode(to encoder: any Encoder) throws {
        guard encoder.userInfo[Self.compactForm] as? Bool == true else {
            var array = encoder.unkeyedContainer()
            for rule in self { try array.encode(rule) }
            return
        }
        var container = encoder.container(keyedBy: Key.self)
        var parts = container.nestedUnkeyedContainer(forKey: .parts)
        for segment in segments {
            switch segment {
            case .rules(let rules): try parts.encode(Part(rules: rules))
            case .entries(let entries): try parts.encode(Part(group: entries.groupID, entries: entries.words(in: 0..<entries.count)))
            }
        }
    }

    public init(from decoder: any Decoder) throws {
        if var array = try? decoder.unkeyedContainer() {
            var rules: [Rule] = []
            while !array.isAtEnd { rules.append(try array.decode(Rule.self)) }
            self.init(rules)
            return
        }
        var parts = try decoder.container(keyedBy: Key.self).nestedUnkeyedContainer(forKey: .parts)
        self.init()
        while !parts.isAtEnd {
            let part = try parts.decode(Part.self)
            if let rules = part.rules { append(contentsOf: rules) }
            guard let entries = part.entries else { continue }
            guard let group = part.group, let list = RuleList(words: entries, groupID: group) else {
                throw DecodingError.dataCorruptedError(in: parts, debugDescription: "Invalid blocklist entries")
            }
            append(list)
        }
        pack()
    }

    /// The entries of one group from their words. Nil when one of them is no list entry.
    init?(words: String, groupID: String) {
        var words = words
        let list = words.withUTF8 { bytes -> RuleList? in
            var assembly = Assembly(groupID: groupID)
            for word in bytes.split(separator: UInt8(ascii: " ")) { guard assembly.add(word: word) else { return nil } }
            return assembly.finish()
        }
        guard let list else { return nil }
        self = list
    }
}

extension ListEntries {
    /// The entries in `range` as words, in order.
    func words(in range: Range<Int>) -> String {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(range.count * 24)
        for index in range {
            if index != range.lowerBound { bytes.append(UInt8(ascii: " ")) }
            let (kind, position) = (kind(at: index), position(at: index))
            let derived = withValue(at: index) { ListEntryID(groupID: groupID, kind: kind.isName ? .domain : .address, value: $0) }
            let ownID = shortID(at: index) != derived
            if ownID || kind != .domain || position != .unsaid { bytes += [position.letter, kind.letter] }
            withValue(at: index) { bytes.append(contentsOf: $0) }
            if ownID { bytes += [UInt8(ascii: ",")] + id(at: index).utf8 }
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}

private extension RuleList.Assembly {
    mutating func add(word: Slice<UnsafeBufferPointer<UInt8>>) -> Bool {
        // No finished name begins with one of the letters for the switch.
        guard let first = word.first, let position = ListEntry.Switch(letter: first) else { return addEntry(.domain, .unsaid, word, id: nil) }
        guard let kind = word.dropFirst().first.flatMap(ListEntry.Kind.init(letter:)) else { return false }
        let rest = word.dropFirst(2)
        guard let comma = rest.firstIndex(of: UInt8(ascii: ",")) else { return addEntry(kind, position, rest, id: nil) }
        return addEntry(kind, position, rest[..<comma], id: rest[(comma + 1)...])
    }
    private mutating func addEntry(
        _ kind: ListEntry.Kind, _ position: ListEntry.Switch, _ value: Slice<UnsafeBufferPointer<UInt8>>, id: Slice<UnsafeBufferPointer<UInt8>>?
    ) -> Bool {
        guard ListEntry.isFinished(value, kind) else { return false }
        guard let id else {
            add(kind, position, derivingIDOf: value)
            return true
        }
        guard ListEntry.isPlainID(id) else { return false }
        add(kind, position, id: id, value: value)
        return true
    }
}
