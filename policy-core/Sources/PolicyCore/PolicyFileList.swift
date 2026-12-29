import Foundation

/// One list of a policy file as it was read, with the line every name stands on.
public struct PolicyFileList: Sendable {
    public let source: PolicyFile.List
    /// The names to block (`BlocklistParser`), sorted.
    public let names: [String]
    /// The first line that names each name.
    public let lines: [String: Int]
    /// Lines that name nothing new.
    public let repeatedLines: [Int]
    public let rejectedLines: [Int]
    /// The names refused because every site under them would be blocked (`co.uk`), by line. Their lines are among `rejectedLines`.
    public let publicSuffixes: [Int: String]
    /// Names the list itself takes out again with `@@` lines.
    public let removedByList: Int

    /// Refuses a list without a single name: an emptied or replaced file must not take the protection away.
    /// - Parameter isPublicSuffix: as in `BlocklistParser.parse`.
    public init(_ source: PolicyFile.List, data: Data, isPublicSuffix: (String) -> Bool = { _ in false }) throws {
        let parsed: BlocklistParseResult
        do { parsed = try BlocklistParser.parse(data, isPublicSuffix: isPublicSuffix) } catch { throw PolicyFileError(["\(source.path): \(error)"]) }
        guard !parsed.domains.isEmpty else {
            throw PolicyFileError(["\(source.path): no name to block in it. To stop using the list, take it out of the policy file"])
        }
        self.source = source
        names = parsed.domains
        rejectedLines = parsed.rejectedLineNumbers
        removedByList = parsed.domainsRemovedByExceptions
        let kept = Set(names)
        var first: [String: Int] = [:]
        var repeated: [Int] = []
        var suffixes: [Int: String] = [:]
        for (line, listed) in try BlocklistParser.namesByLine(data) {
            if let suffix = listed.first(where: isPublicSuffix) { suffixes[line] = suffix }
            let blocked = listed.filter(kept.contains)
            let new = blocked.filter { first[$0] == nil }
            for name in new { first[name] = line }
            if new.isEmpty, !blocked.isEmpty { repeated.append(line) }
        }
        lines = first
        repeatedLines = repeated
        publicSuffixes = suffixes
    }

    /// The text of a list file with these names.
    public static func text(_ names: [String]) -> Data { Data((names.joined(separator: "\n") + "\n").utf8) }
}
