import CoreTransferable
import Foundation
import UniformTypeIdentifiers

/// What the pointer carries while something is dragged: from a list in the app to another page, or from the Finder or a browser into the app.
/// Other apps receive it as text.
public enum Carried: Codable, Equatable, Sendable {
    /// A site or an address, "ads.example.com".
    case site(String)
    /// Several of them, from text with one in each line.
    case sites([String])
    /// An app, by the path of its program, or of its bundle when it comes from the Finder.
    case app(String)
    /// Rules, by their IDs, and what they are called elsewhere.
    case rules([String], text: String)
    /// Any other file from the Finder.
    case file(URL)

    /// What another app gets, and what is copied.
    public var text: String {
        switch self {
        case .site(let name): name
        case .sites(let names): names.joined(separator: "\n")
        case .app(let path): path
        case .rules(_, let text): text
        case .file(let url): url.path
        }
    }
    /// The site, whether the site itself was dragged or a link to it. nil for several.
    public var site: String? { if case .site(let name) = self { name } else { nil } }
    /// The site or the sites.
    public var sites: [String] {
        switch self {
        case .site(let name): [name]
        case .sites(let names): names
        default: []
        }
    }
    public var app: String? { if case .app(let path) = self { path } else { nil } }
    public var ruleIDs: [String]? { if case .rules(let ids, _) = self { ids } else { nil } }
    public var file: URL? { if case .file(let url) = self { url } else { nil } }

    /// A file or a web address from another app.
    init?(_ url: URL) {
        if url.isFileURL {
            self = url.pathExtension == "app" ? .app(url.path) : .file(url)
        } else if let host = SiteEntry.host(in: url.absoluteString) {
            self = .site(host)
        } else {
            return nil
        }
    }
    /// Text from another app, when it names a site, or nothing but sites.
    init?(_ text: String) {
        if let host = SiteEntry.host(in: text) {
            self = .site(host)
            return
        }
        let (hosts, others) = SiteEntry.several(in: text)
        guard let first = hosts.first, others.isEmpty else { return nil }
        self = hosts.count == 1 ? .site(first) : .sites(hosts)
    }
}

extension Carried {
    /// What a place can take. A place lights up only for what it takes, so each kind has a mark that can be read while something is dragged.
    enum Kind: CaseIterable, Sendable { case site, app, rules, file }
    var kind: Kind {
        switch self {
        case .site, .sites: .site
        case .app: .app
        case .rules: .rules
        case .file: .file
        }
    }
}

/// What the app's own windows hand each other. `deployment/generate.py` declares these in the app's Info.plist.
extension UTType {
    static let openConnectionItem = UTType(exportedAs: "local.openconnection.item")
    static let openConnectionSite = UTType(exportedAs: "local.openconnection.item.site")
    static let openConnectionApp = UTType(exportedAs: "local.openconnection.item.app")
    static let openConnectionRules = UTType(exportedAs: "local.openconnection.item.rules")
    static let openConnectionRuleRow = UTType(exportedAs: "local.openconnection.row.rule")
    static let openConnectionEntryRow = UTType(exportedAs: "local.openconnection.row.entry")
    static let openConnectionBlockedRow = UTType(exportedAs: "local.openconnection.row.blocked")
    static let openConnectionAllowedRow = UTType(exportedAs: "local.openconnection.row.allowed")
    static let openConnectionAppRow = UTType(exportedAs: "local.openconnection.row.app")
}

/// Which list a dragged row comes from. Rows are dragged across their own list on the way somewhere else, and it must not light up for them.
enum RowMark {
    case rule, entry, blocked, allowed, app
    var type: UTType {
        switch self {
        case .rule: .openConnectionRuleRow
        case .entry: .openConnectionEntryRow
        case .blocked: .openConnectionBlockedRow
        case .allowed: .openConnectionAllowedRow
        case .app: .openConnectionAppRow
        }
    }
    func provider(_ item: Carried) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.register(item)
        provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .ownProcess) { done in
            done(Data(), nil)
            return nil
        }
        return provider
    }
}

extension Carried: Transferable {
    private struct NothingToTake: Error {}
    public static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .openConnectionItem).visibility(.ownProcess)
        mark(.site, as: .openConnectionSite)
        mark(.app, as: .openConnectionApp)
        mark(.rules, as: .openConnectionRules)
        ProxyRepresentation(exporting: \.text)
        ProxyRepresentation { (url: URL) in try taken(Carried(url)) }
        ProxyRepresentation { (text: String) in try taken(Carried(text)) }
    }
    private static func mark(_ kind: Kind, as type: UTType) -> some TransferRepresentation<Carried> {
        DataRepresentation(exportedContentType: type) { (_: Carried) in Data() }.visibility(.ownProcess).exportingCondition { $0.kind == kind }
    }
    private static func taken(_ item: Carried?) throws -> Carried {
        guard let item else { throw NothingToTake() }
        return item
    }
}
