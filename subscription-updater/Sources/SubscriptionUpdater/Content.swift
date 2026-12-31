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
        // Look at whole lines only: the last line of a truncated head may be cut in the middle.
        var sample = BlocklistParser.splitLines(text)
        if data.count > head.count, sample.count > 1 { sample.removeLast() }
        if AddressListParser.looksLikeAddressList(sample) { return .addressList }
        return .domainList
    }
}

public enum LSRulesParsers {
    /// Parses with PolicyCore's documented .lsrules importer. Remote files are third-party content that may
    /// gain keys in newer Little Snitch releases, so unknown keys are ignored and reported instead of failing the update.
    public static let policyCore: LSRulesParser = { data, groupID in
        try LSRulesImporter.import(data, options: LSRulesImportOptions(groupID: groupID, unknownKeys: .reportAndIgnore)).rules
    }
}
