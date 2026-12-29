import CoreTransferable
import Foundation
import UniformTypeIdentifiers

/// What the pointer carries while something is dragged: from a list in the app to another page, or from the Finder or a browser into the app.
/// Other apps receive it as text.
public enum Carried: Codable, Equatable, Sendable {
    /// A site or an address, "ads.example.com".
    case site(String)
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
        case .app(let path): path
        case .rules(_, let text): text
        case .file(let url): url.path
        }
    }
    /// The site, whether the site itself was dragged or a link to it.
    public var site: String? { if case .site(let name) = self { name } else { nil } }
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
    /// Text from another app, when it names a site.
    init?(_ text: String) {
        guard let host = SiteEntry.host(in: text) else { return nil }
        self = .site(host)
    }
}

extension UTType {
    /// What the app's own windows hand each other. `deployment/generate.py` declares it in the app's Info.plist.
    static let openConnectionItem = UTType(exportedAs: "local.openconnection.item")
}

extension Carried: Transferable {
    private struct NothingToTake: Error {}
    public static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .openConnectionItem).visibility(.ownProcess)
        ProxyRepresentation(exporting: \.text)
        ProxyRepresentation { (url: URL) in try taken(Carried(url)) }
        ProxyRepresentation { (text: String) in try taken(Carried(text)) }
    }
    private static func taken(_ item: Carried?) throws -> Carried {
        guard let item else { throw NothingToTake() }
        return item
    }
}
