import Foundation

/// A folder of plain blocklists described by one JSON file, which the user can edit, keep under version control and copy between Macs.
/// Reading one changes nothing: `PolicyFilePlan` says what it would change, and only an explicit apply sends that to the service.
///
/// `schemaVersion` 1:
/// - `mode`: `preview` (may be checked and compared, never applied) or `enforce`.
/// - `profiles`: for each profile the lists that apply in it. A profile that is not named keeps every list.
/// - `denyLists`: `id`, `path` (relative, below the file's folder, `.txt`) and `format`.
/// - `exceptions`: `id`, `domain`, `lists`, and optionally `profiles` (without it, all), `expiresAt` and `includesSubdomains`.
public struct PolicyFile: Equatable, Sendable {
    public enum Mode: String, Sendable { case preview, enforce }
    /// The two names the interchange format has for a list's form. `BlocklistParser` reads both, line by line.
    public enum ListFormat: String, Sendable, CaseIterable {
        case domains = "domain-subset-v1"
        case hosts = "hosts-v1"
    }
    public struct List: Equatable, Sendable {
        public var id: String
        public var path: String
        public var format: ListFormat
        public init(id: String, path: String, format: ListFormat) {
            self.id = id
            self.path = path
            self.format = format
        }
    }
    public struct Exception: Equatable, Sendable {
        public var id: String
        public var domain: String
        public var includesSubdomains: Bool
        public var lists: [String]
        /// Nil: in every profile.
        public var profiles: [String]?
        public var expiresAt: Date?
    }
    public var mode: Mode
    public var profiles: [String: [String]]
    public var lists: [List]
    public var exceptions: [Exception]
    public init(mode: Mode, profiles: [String: [String]], lists: [List], exceptions: [Exception]) {
        self.mode = mode
        self.profiles = profiles
        self.lists = lists
        self.exceptions = exceptions
    }

    public static let schemaVersion = 1
    public static let maximumBytes = 1024 * 1024
    static let maximumItems = 128
    static let maximumExceptions = 4096
    static let maximumPathBytes = 180
}

/// Everything wrong with a policy file, each with the place it is at.
public struct PolicyFileError: Error, Equatable, Sendable, CustomStringConvertible {
    public let problems: [String]
    public init(_ problems: [String]) { self.problems = problems }
    public var description: String { problems.joined(separator: "\n") }
}

extension PolicyFile {
    /// Reads the file's JSON. Unknown keys, duplicate keys and IDs, references to nothing, impossible dates and paths that could leave the
    /// folder are refused, all in one answer. The limits are checked before anything is built from a list.
    public init(parsing data: Data) throws {
        let root: JSONValue
        do { root = try StrictJSON.parse(data, maximumBytes: Self.maximumBytes) } catch { throw PolicyFileError(["\(error)"]) }
        var reader = PolicyFileReader()
        guard let file = reader.file(root), reader.problems.isEmpty else { throw PolicyFileError(reader.problems) }
        self = file
    }

    /// The JSON of this file. The same file always gives the same bytes.
    public func serialized() -> Data {
        func texts(_ values: [String]) -> JSONValue { .array(values.map(JSONValue.string)) }
        let root: [String: JSONValue] = [
            "schemaVersion": .number(String(Self.schemaVersion)), "mode": .string(mode.rawValue), "profiles": .object(profiles.mapValues(texts)),
            "denyLists": .array(lists.map { .object(["id": .string($0.id), "path": .string($0.path), "format": .string($0.format.rawValue)]) }),
            "exceptions": .array(
                exceptions.map { exception in
                    var members: [String: JSONValue] = [
                        "id": .string(exception.id), "domain": .string(exception.domain), "lists": texts(exception.lists)
                    ]
                    if exception.includesSubdomains { members["includesSubdomains"] = .bool(true) }
                    if let profiles = exception.profiles { members["profiles"] = texts(profiles) }
                    if let end = exception.expiresAt { members["expiresAt"] = .string(PolicyFileReader.text(of: end)) }
                    return .object(members)
                })
        ]
        let order = ["schemaVersion", "mode", "profiles", "denyLists", "exceptions", "id", "path", "format", "domain", "includesSubdomains", "lists"]
        return Data((JSONValue.object(root).serialized(keyOrder: order) + "\n").utf8)
    }

    /// The name an exception can be for, or nil when `text` is none.
    static func domain(_ text: String) -> String? {
        guard let name = HostnameNormalizer.aceName(text, trailingDot: .stripOne), name.contains("."), IPAddress(name) == nil else { return nil }
        return name
    }
    /// `^[a-z][a-z0-9_-]{0,47}$`
    static func isID(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        guard (1...48).contains(bytes.count), (97...122).contains(bytes[0]) else { return false }
        return bytes.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == UInt8(ascii: "_") || $0 == UInt8(ascii: "-") }
    }
    /// A name as an ID: lowercase, with `-` for everything an ID cannot hold.
    static func id(from text: String) -> String {
        let mapped = text.lowercased().unicodeScalars.map { (97...122).contains($0.value) || (48...57).contains($0.value) || $0 == "_" ? Character($0) : "-" }
        let id = String(mapped.prefix(46))
        return isID(id) ? id : String(("p-" + id).prefix(48))
    }
    /// Parts of letters, digits, `_` and `-`, the last one with `.txt`: no root, no `..`, no hidden file.
    static func isListPath(_ text: String) -> Bool {
        guard text.utf8.count <= maximumPathBytes, text.hasSuffix(".txt") else { return false }
        return text.dropLast(4).split(separator: "/", omittingEmptySubsequences: false).allSatisfy { part in
            !part.isEmpty
                && part.utf8.allSatisfy {
                    (97...122).contains($0) || (65...90).contains($0) || (48...57).contains($0) || $0 == UInt8(ascii: "_") || $0 == UInt8(ascii: "-")
                }
        }
    }
}

/// Reads the values of a policy file and collects every problem with its place.
struct PolicyFileReader {
    var problems: [String] = []

    mutating func file(_ root: JSONValue) -> PolicyFile? {
        guard let members = object(root, "policy file", required: ["schemaVersion", "mode", "profiles", "denyLists", "exceptions"]) else { return nil }
        guard members["schemaVersion"] == .number(String(PolicyFile.schemaVersion)) else {
            problems.append("schemaVersion: only version \(PolicyFile.schemaVersion) can be read")
            return nil
        }
        let mode = choice(members["mode"], "mode", PolicyFile.Mode.init(rawValue:))
        let lists = items(members["denyLists"], "denyLists", limit: PolicyFile.maximumItems).enumerated().compactMap { list($1, "denyLists[\($0)]") }
        unique(lists.map(\.id), "denyLists: ID")
        unique(lists.map(\.path), "denyLists: path")
        let known = Set(lists.map(\.id))
        var profiles: [String: [String]] = [:]
        if case .object(let named)? = members["profiles"], named.count <= PolicyFile.maximumItems {
            for (name, value) in named.sorted(by: { $0.key < $1.key }) {
                if !PolicyFile.isID(name) { problems.append("profiles: '\(name)' is not an ID") }
                profiles[name] = references(value, "profiles.\(name)", to: known, what: "list")
            }
        } else {
            problems.append("profiles: an object with at most \(PolicyFile.maximumItems) profiles is needed")
        }
        let exceptions = items(members["exceptions"], "exceptions", limit: PolicyFile.maximumExceptions).enumerated().compactMap {
            exception($1, "exceptions[\($0)]", lists: known, profiles: Set(profiles.keys))
        }
        unique(exceptions.map(\.id), "exceptions: ID")
        return mode.map { PolicyFile(mode: $0, profiles: profiles, lists: lists, exceptions: exceptions) }
    }

    private mutating func list(_ value: JSONValue, _ place: String) -> PolicyFile.List? {
        guard let members = object(value, place, required: ["id", "path", "format"]) else { return nil }
        let id = identifier(members["id"], "\(place).id")
        let format = choice(members["format"], "\(place).format", PolicyFile.ListFormat.init(rawValue:))
        guard case .string(let path)? = members["path"], PolicyFile.isListPath(path) else {
            problems.append("\(place).path: a .txt file below the policy file's folder is needed, with letters, digits, '-' and '_' in its name")
            return nil
        }
        guard let id, let format else { return nil }
        return PolicyFile.List(id: id, path: path, format: format)
    }

    private mutating func exception(_ value: JSONValue, _ place: String, lists: Set<String>, profiles: Set<String>) -> PolicyFile.Exception? {
        guard let members = object(value, place, required: ["id", "domain", "lists"], optional: ["profiles", "expiresAt", "includesSubdomains"]) else {
            return nil
        }
        let id = identifier(members["id"], "\(place).id")
        let named = references(members["lists"], "\(place).lists", to: lists, what: "list", atLeast: 1)
        let bound = members["profiles"].map { references($0, "\(place).profiles", to: profiles, what: "profile", atLeast: 1) }
        var result = PolicyFile.Exception(id: id ?? "", domain: "", includesSubdomains: false, lists: named, profiles: bound, expiresAt: nil)
        if case .string(let text)? = members["domain"], let name = PolicyFile.domain(text) {
            result.domain = name
        } else {
            problems.append("\(place).domain: a host name with a dot is needed")
        }
        if let text = members["expiresAt"] {
            if case .string(let text) = text, let date = Self.date(text) {
                result.expiresAt = date
            } else {
                problems.append("\(place).expiresAt: a date that exists is needed, as 2030-01-31T10:00:00Z")
            }
        }
        if let flag = members["includesSubdomains"] {
            if case .bool(let value) = flag {
                result.includesSubdomains = value
            } else {
                problems.append("\(place).includesSubdomains: true or false is needed")
            }
        }
        return id == nil ? nil : result
    }

    // MARK: values

    private mutating func object(_ value: JSONValue, _ place: String, required: [String], optional: [String] = []) -> [String: JSONValue]? {
        guard case .object(let members) = value else {
            problems.append("\(place): an object is needed")
            return nil
        }
        for key in members.keys.sorted() where !required.contains(key) && !optional.contains(key) { problems.append("\(place): unknown key '\(key)'") }
        let missing = required.filter { members[$0] == nil }
        problems += missing.map { "\(place): '\($0)' is missing" }
        return missing.isEmpty ? members : nil
    }
    private mutating func items(_ value: JSONValue?, _ place: String, limit: Int) -> [JSONValue] {
        guard case .array(let items)? = value, items.count <= limit else {
            problems.append("\(place): a list of at most \(limit) items is needed")
            return []
        }
        return items
    }
    private mutating func identifier(_ value: JSONValue?, _ place: String) -> String? {
        if case .string(let text)? = value, PolicyFile.isID(text) { return text }
        problems.append("\(place): an ID is needed: a lowercase letter, then up to 47 of a-z, 0-9, '-' and '_'")
        return nil
    }
    private mutating func choice<Value>(_ value: JSONValue?, _ place: String, _ make: (String) -> Value?) -> Value? {
        if case .string(let text)? = value, let choice = make(text) { return choice }
        problems.append("\(place): unknown value")
        return nil
    }
    private mutating func references(_ value: JSONValue?, _ place: String, to known: Set<String>, what: String, atLeast minimum: Int = 0) -> [String] {
        let names = items(value, place, limit: PolicyFile.maximumItems).compactMap { item -> String? in
            if case .string(let text) = item, known.contains(text) { return text }
            if case .string(let text) = item { problems.append("\(place): there is no \(what) '\(text)'") } else { problems.append("\(place): IDs are needed") }
            return nil
        }
        if names.count < minimum { problems.append("\(place): at least one \(what) is needed") }
        unique(names, "\(place):")
        return names
    }
    private mutating func unique(_ names: [String], _ place: String) {
        var seen: Set<String> = []
        for name in names where !seen.insert(name).inserted { problems.append("\(place) '\(name)' is there twice") }
    }

    // MARK: dates

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }
    /// `2030-01-31T10:00:00Z` and nothing else. `Calendar` turns 32 April into 2 May, so the date has to come back as it was written.
    static func date(_ text: String) -> Date? {
        let digits = text.split(whereSeparator: { "-T:Z".contains($0) }).compactMap { Int($0) }
        guard text.utf8.count == 20, digits.count == 6 else { return nil }
        let parts = DateComponents(year: digits[0], month: digits[1], day: digits[2], hour: digits[3], minute: digits[4], second: digits[5])
        guard let date = calendar.date(from: parts), Self.text(of: date) == text else { return nil }
        return date
    }
    static func text(of date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(
            format: "%04d-%02d-%02dT%02d:%02d:%02dZ", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0, parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0)
    }
}
