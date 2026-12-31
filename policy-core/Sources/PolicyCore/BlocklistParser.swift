import Foundation

/// What a list of names holds. `BlocklistParser` reads it.
public struct BlocklistParseResult: Sendable, Equatable {
    /// Names to block (lowercase ACE, sorted) after the exceptions. Each covers everything below it, whichever way its line was written.
    public var domains: [String]
    /// 1-based numbers of the lines that block nothing because they are malformed or beyond what a list of names can say.
    public var rejectedLineNumbers: [Int]
    /// Names of valid `@@||name^` exceptions (sorted).
    public var exceptionDomains: [String] = []
    /// Names left out because an exception covers them.
    public var domainsRemovedByExceptions = 0
    /// Exceptions below a name that stays blocked. A list that only denies cannot say "all but this child", so the block stays.
    public var unrepresentableExceptions = 0
    /// Element-hiding, scriptlet and similar rules, which are about pages and not about connections.
    public var cosmeticRuleCount = 0
    /// Lines that name a public suffix such as `co.uk`, which would block (or let through) every site under it. Also in `rejectedLineNumbers`.
    public var publicSuffixCount = 0
    /// Adblock rules outside the supported part: paths, wildcards, ports, restrictive options, `$badfilter`. Also in `rejectedLineNumbers`.
    public var unsupportedRuleCount = 0

    public init(domains: [String], rejectedLineNumbers: [Int]) {
        self.domains = domains
        self.rejectedLineNumbers = rejectedLineNumbers
    }
}

/// Reads lists of names. Each line is judged by itself, so a file may mix the forms: `name`, `*.name`, `0.0.0.0 name name` (hosts file) and the part
/// of the Adblock syntax that names a domain, `||name^` and `@@||name^`. `name` and `||name^` mean the same: the name and all below it.
/// No network requests.
public enum BlocklistParser {
    static let maximumBytes = 16 * 1024 * 1024
    static let maximumLineBytes = 4096
    /// Options that do not narrow what a domain block covers.
    private static let neutralBlockOptions: Set<String> = ["important", "all"]
    /// Options that, for an exception, still mean "do not block this domain".
    private static let neutralExceptionOptions: Set<String> = ["important", "all", "document", "doc"]
    private static let cosmeticExceptionOptions: Set<String> = ["elemhide", "generichide", "specifichide", "ehide", "ghide", "shide"]
    private static let cosmeticMarkers = ["##", "#@#", "#?#", "#$#", "#%#", "#@$#", "#@?#", "#@%#", "$$", "$@$"]
    private static let hostStop: Set<Character> = ["^", "/", "$", "*", "|", ":", "?", "#", "&", "="]
    private static let sinkholes: Set<String> = ["0.0.0.0", "127.0.0.1", "::", "::1"]

    private enum Line {
        case nothing, cosmetic, unsupported, invalid
        case block([String], important: Bool)
        /// A hosts-file line with names that are none. The others on it count.
        case partly([String])
        case except(String, important: Bool)
    }

    /// - Parameter isPublicSuffix: whether sites of different owners are registered directly under a name. The caller has the list of them;
    ///   without it only names without a dot are refused.
    public static func parse(_ data: Data, isPublicSuffix: (String) -> Bool = { _ in false }) throws -> BlocklistParseResult {
        var result = BlocklistParseResult(domains: [], rejectedLineNumbers: [])
        var blocked = Set<String>()
        var important = Set<String>()
        var excepted = Set<String>()
        var importantlyExcepted = Set<String>()
        func refuseSuffix(_ index: Int) {
            result.publicSuffixCount += 1
            result.rejectedLineNumbers.append(index + 1)
        }
        for (index, original) in try lines(of: data).enumerated() {
            switch original.utf8.count > maximumLineBytes ? .invalid : classify(original) {
            case .nothing: break
            case .cosmetic: result.cosmeticRuleCount += 1
            case .invalid: result.rejectedLineNumbers.append(index + 1)
            case .unsupported:
                result.unsupportedRuleCount += 1
                result.rejectedLineNumbers.append(index + 1)
            case .block(let listed, let isImportant):
                let names = listed.filter { !isPublicSuffix($0) }
                if names.count < listed.count { refuseSuffix(index) }
                blocked.formUnion(names)
                if isImportant { important.formUnion(names) }
            case .partly(let listed):
                let names = listed.filter { !isPublicSuffix($0) }
                if names.count < listed.count { result.publicSuffixCount += 1 }
                blocked.formUnion(names)
                result.rejectedLineNumbers.append(index + 1)
            case .except(let name, let isImportant):
                guard !isPublicSuffix(name) else {
                    refuseSuffix(index)
                    break
                }
                excepted.insert(name)
                if isImportant { importantlyExcepted.insert(name) }
            }
        }
        // An exception takes out its name and all below it, except an `$important` block: in Adblock lists an ordinary exception does not
        // override that one (BUG-SUB-04), only an `$important` one does.
        let kept = excepted.isEmpty ? blocked : blocked.filter { !covers(important.contains($0) ? importantlyExcepted : excepted, $0) }
        result.domainsRemovedByExceptions = blocked.count - kept.count
        result.unrepresentableExceptions = excepted.count { !kept.contains($0) && covers(kept, $0) }
        result.domains = kept.sorted()
        result.exceptionDomains = excepted.sorted()
        return result
    }

    private static func lines(of data: Data) throws -> [String] {
        guard data.count <= maximumBytes, var text = String(data: data, encoding: .utf8) else {
            throw PolicyError.invalid("Blocklist must be UTF-8 and at most 16 MiB")
        }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        return splitLines(text)
    }

    /// The names each line blocks by itself, with the 1-based number of the line. Lines that block nothing are left out.
    static func namesByLine(_ data: Data) throws -> [(line: Int, names: [String])] {
        try lines(of: data).enumerated().compactMap { index, line in
            guard line.utf8.count <= maximumLineBytes else { return nil }
            switch classify(line) {
            case .block(let names, _), .partly(let names): return names.isEmpty ? nil : (index + 1, names)
            default: return nil
            }
        }
    }

    /// Whether `name` alone on a line blocks it.
    static func reads(_ name: String) -> Bool { domain(name)?.contains(".") == true }

    /// Whether `names` holds `name` or a parent of it.
    static func covers(_ names: Set<String>, _ name: String) -> Bool {
        var rest = Substring(name)
        while true {
            if names.contains(String(rest)) { return true }
            guard let dot = rest.firstIndex(of: ".") else { return false }
            rest = rest[rest.index(after: dot)...]
        }
    }

    private static func classify(_ original: String) -> Line {
        var line = original.trimmingCharacters(in: .whitespaces)
        if line.isEmpty || line.hasPrefix("!") || line.hasPrefix("[") && line.hasSuffix("]") { return .nothing }
        // A cosmetic rule holds a "#" right after its domain; a "#" after a space starts a comment.
        // Bytes, since most lines of a long list have neither sign and are read a second time only for them.
        let hasHash = line.utf8.contains(UInt8(ascii: "#"))
        if hasHash, let comment = line.indices.first(where: { line[$0] == "#" && $0 > line.startIndex && line[line.index(before: $0)].isWhitespace }) {
            line = line[..<comment].trimmingCharacters(in: .whitespaces)
        }
        // Before the plain form: `name##.banner` is about the pages of that name and must not block it.
        if hasHash || line.utf8.contains(UInt8(ascii: "$")), cosmeticMarkers.contains(where: { line.contains($0) }) { return .cosmetic }
        if line.hasPrefix("||") || line.hasPrefix("@@") { return adblockRule(line) }
        return names(hasHash ? String(line.prefix { $0 != "#" }) : line)
    }

    /// `name`, or a hosts-file line with any number of them. A name without a dot stands for a whole top-level domain: hosts files list
    /// `localhost`, `local` and `ip6-localhost` for the machine itself, which is not a wish to block every `.local` device.
    private static func names(_ line: String) -> Line {
        let fields = line.split(whereSeparator: \.isWhitespace).map(String.init)
        guard let first = fields.first else { return .nothing }
        let isHostsLine = fields.count > 1 && sinkholes.contains(first)
        // Lists in the wildcard form write `*.name` for what `name` means here already.
        let names = isHostsLine ? Array(fields.dropFirst()) : fields.map { $0.hasPrefix("*.") ? String($0.dropFirst(2)) : $0 }
        let normalized = names.compactMap(domain)
        guard isHostsLine || names.count == 1, !normalized.isEmpty else { return .invalid }
        let blockable = normalized.filter { $0.utf8.contains(UInt8(ascii: ".")) }
        if normalized.count < names.count { return .partly(blockable) }
        return isHostsLine || normalized == ["localhost"] || !blockable.isEmpty ? .block(blockable, important: false) : .invalid
    }

    /// `||name^` or `@@||name^`, with nothing after it but options that leave its meaning alone. Everything else is counted, never guessed at.
    private static func adblockRule(_ line: String) -> Line {
        let isException = line.hasPrefix("@@")
        let body = line.dropFirst(isException ? 2 : 0)
        guard body.hasPrefix("||") else { return .unsupported }
        let host = body.dropFirst(2).prefix { !hostStop.contains($0) }
        let rest = body.dropFirst(2 + host.count)
        guard !host.isEmpty, rest.hasPrefix("^"), rest.count == 1 || rest.dropFirst().hasPrefix("$") else { return .unsupported }
        let listed = rest.count == 1 ? [] : rest.dropFirst(2).split(separator: ",", omittingEmptySubsequences: false)
        let options = listed.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        guard options.allSatisfy((isException ? neutralExceptionOptions : neutralBlockOptions).contains) else {
            return isException && options.contains(where: cosmeticExceptionOptions.contains) ? .cosmetic : .unsupported
        }
        // `||com^` would block a whole top-level domain.
        guard let name = domain(String(host)), name.contains(".") else { return .invalid }
        let isImportant = options.contains("important")
        return isException ? .except(name, important: isImportant) : .block([name], important: isImportant)
    }

    /// The name as it is matched (lowercase ACE, no trailing dot); nil for anything that is not a name. Underscores are refused in list
    /// entries (our own choice).
    private static func domain(_ text: String) -> String? {
        guard let name = HostnameNormalizer.aceName(text, trailingDot: .stripOne), !name.isEmpty, IPAddress(name) == nil, !name.contains("_")
        else { return nil }
        return name
    }

    /// Splits on CRLF, LF and CR, one break each (BUG-SUB-02). `components(separatedBy: .newlines)` splits the CR and the LF of a CRLF apart,
    /// which doubles every later line number.
    public static func splitLines(_ text: String) -> [String] {
        var lines: [String] = []
        var current = ""
        var previousWasCR = false
        for character in text.unicodeScalars {
            if character == "\n" && previousWasCR {
                previousWasCR = false
                continue
            }
            previousWasCR = character == "\r"
            if character == "\r" || character == "\n" || character == "\u{2028}" || character == "\u{2029}" || character == "\u{0B}"
                || character == "\u{0C}" || character == "\u{85}"
            {
                lines.append(current)
                current = ""
            } else {
                current.unicodeScalars.append(character)
            }
        }
        lines.append(current)
        return lines
    }

    /// Deny rules, one per name.
    public static func rules(from result: BlocklistParseResult, groupID: String) -> RuleList { rules(for: result.domains, groupID: groupID) }
    public static func rules(for names: [String], groupID: String) -> RuleList { RuleList(names: names, groupID: groupID) }

    public static func validateSubscriptionURL(_ value: String) throws -> URL {
        guard let parts = URLComponents(string: value), parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty, parts.user == nil,
            parts.password == nil, parts.fragment == nil, let url = parts.url
        else { throw PolicyError.invalid("List address must use HTTPS, without credentials or fragment") }
        return url
    }
}
