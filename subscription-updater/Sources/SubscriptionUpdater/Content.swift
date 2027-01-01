import Foundation
import PolicyCore

public enum ContentFormat: Sendable, Equatable { case domainList, lsrules, addressList }

public typealias LSRulesParser = @Sendable (Data, _ groupID: String) throws -> [Rule]

public enum ContentSniffer {
    /// Decides how to parse a body. Rejects HTML/XML error pages and binary data regardless of declared type.
    public static func detect(_ data: Data, contentType: String?) throws -> ContentFormat {
        let declared = (contentType ?? "").split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
        if declared == "text/html" || declared == "application/xhtml+xml" || declared.hasSuffix("xml") {
            throw FetchError.unexpectedContent("the server calls it \(declared), not a list")
        }
        if declared.hasPrefix("image/") || declared.hasPrefix("audio/") || declared.hasPrefix("video/")
            || declared == "application/octet-stream" && data.prefix(4096).contains(0)
        {
            throw FetchError.unexpectedContent("the server calls it \(declared), not a list")
        }
        let head = data.prefix(4096)
        if head.contains(0) { throw FetchError.unexpectedContent("it is binary data") }
        guard data.count > 0 else { throw FetchError.unexpectedContent("it is empty") }
        var text = String(decoding: head, as: UTF8.self)
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        let trimmed = text.drop { $0.isWhitespace }
        let lower = trimmed.lowercased()
        // No list format starts with "<", while an error page may start with a comment, `<script>` or `<center>` and be labelled plain text.
        if trimmed.first == "<" { throw FetchError.unexpectedContent("it is a web page, not a list") }
        // `[Adblock Plus 2.0]` starts like a JSON array, so the header is checked first.
        let isAdblockHeader = lower.hasPrefix("[adblock") || lower.hasPrefix("[ublock")
        if !isAdblockHeader, trimmed.first == "{" || trimmed.first == "[" || declared == "application/json" { return .lsrules }
        if AddressListParser.looksLikeAddressList(sample(data)) { return .addressList }
        return .domainList
    }

    private static let sampleLines = 200

    /// The first lines that say something, however far down they are: a list may open with kilobytes of comments, which say nothing
    /// about its form.
    private static func sample(_ data: Data) -> [String] {
        var lines: [String] = []
        var rest = data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data[...]
        while lines.count < sampleLines, !rest.isEmpty {
            let end = rest.firstIndex { $0 == 0x0A || $0 == 0x0D } ?? rest.endIndex
            let line = String(decoding: rest[rest.startIndex..<end], as: UTF8.self)
            rest = rest[end...].dropFirst()
            switch AddressListParser.classify(line) {
            case .skip, .comment: continue
            case .entry, .wholeSpace, .invalid: lines.append(line)
            }
        }
        return lines
    }
}

public enum LSRulesParsers {
    /// Parses with PolicyCore's documented .lsrules importer. Remote files are third-party content that may
    /// gain keys in newer Little Snitch releases, so unknown keys are ignored and reported instead of failing the update.
    public static let policyCore: LSRulesParser = { data, groupID in
        try LSRulesImporter.import(data, options: LSRulesImportOptions(groupID: groupID, unknownKeys: .reportAndIgnore)).rules
    }
}
