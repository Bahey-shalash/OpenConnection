import Foundation
import PolicyCore

public enum ContentFormat: Sendable, Equatable { case domainList, lsrules, adblock, addressList }

public typealias LSRulesParser = @Sendable (Data, _ groupID: String) throws -> [Rule]

public enum ContentSniffer {
    /// Decides how to parse a body. Rejects HTML/XML error pages and binary data regardless of declared type.
    public static func detect(_ data: Data, contentType: String?) throws -> ContentFormat {
        let declared = (contentType ?? "").split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
        if declared == "text/html" || declared == "application/xhtml+xml" || declared.hasSuffix("xml") {
            throw FetchError.unexpectedContent("declared \(declared)")
        }
        if declared.hasPrefix("image/") || declared.hasPrefix("audio/") || declared.hasPrefix("video/")
            || declared == "application/octet-stream" && data.prefix(4096).contains(0)
        {
            throw FetchError.unexpectedContent("declared \(declared)")
        }
        let head = data.prefix(4096)
        if head.contains(0) { throw FetchError.unexpectedContent("binary data") }
        guard data.count > 0 else { throw FetchError.unexpectedContent("empty body") }
        var text = String(decoding: head, as: UTF8.self)
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        let trimmed = text.drop { $0.isWhitespace }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("<!doctype") || lower.hasPrefix("<html") || lower.hasPrefix("<?xml") || lower.hasPrefix("<head") || lower.hasPrefix("<body") {
            throw FetchError.unexpectedContent("markup, not a list")
        }
        // `[Adblock Plus 2.0]` starts like a JSON array, so the header is checked first.
        let isAdblockHeader = lower.hasPrefix("[adblock") || lower.hasPrefix("[ublock")
        if !isAdblockHeader, trimmed.first == "{" || trimmed.first == "[" || declared == "application/json" { return .lsrules }
        // Look at whole lines only: the last line of a truncated head may be cut in the middle.
        var sample = text.components(separatedBy: .newlines)
        if data.count > head.count, sample.count > 1 { sample.removeLast() }
        if looksLikeAdblock(sample) { return .adblock }
        if AddressListParser.looksLikeAddressList(sample) { return .addressList }
        return .domainList
    }

    /// An Adblock header (`[Adblock Plus 2.0]`, `[uBlock Origin]`), or at least half of the non-comment lines in the
    /// adblock rule shapes (`||domain`, `@@...`, cosmetic markers). Hosts and domain lists never contain these.
    static func looksLikeAdblock(_ lines: [String]) -> Bool {
        var rules = 0
        var total = 0
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("!") || line.hasPrefix("#") { continue }
            let lower = line.lowercased()
            if lower.hasPrefix("[adblock") || lower.hasPrefix("[ublock") { return true }
            total += 1
            if line.hasPrefix("||") || line.hasPrefix("@@") || AdblockListParser.cosmeticMarkers.contains(where: { line.contains($0) }) { rules += 1 }
        }
        return rules > 0 && rules * 2 >= total
    }
}

public enum LSRulesParsers {
    /// Parses with PolicyCore's documented .lsrules importer. Remote files are third-party content that may
    /// gain keys in newer vendor releases, so unknown keys are ignored and reported instead of failing the update.
    public static let policyCore: LSRulesParser = { data, groupID in
        try LSRulesImporter.import(data, options: LSRulesImportOptions(groupID: groupID, unknownKeys: .reportAndIgnore)).rules
    }
}
