import Foundation

public enum MonitorFocus: Equatable, Sendable {
    case chart, stalled, totalTraffic24h, sentTraffic24h, receivedTraffic24h, denied24h
}

/// What an `openconnection:` link asks for. The command names mirror the documented commands of the product we study,
/// with our own scheme. Anything unknown is refused, never guessed.
public enum DeepLinkAction: Equatable, Sendable {
    case monitor(MonitorFocus)
    case rules(RuleSidebarItem, showDisabled: Bool)
    case profile(name: String)
    case group(digest: String)
    case settings(SettingsPane?)
    case welcome
    case subscribe(url: URL)
    case importRules(url: URL)
    case unsupported(String)
}

public enum DeepLink {
    public static let scheme = "openconnection"

    /// Accepts `openconnection://monitor/showDeniedConnectionsWithinLast24Hours`, `openconnection://configuration/show-rules?filter=denied`
    /// and the opaque form `openconnection:monitor/selectAndZoomChart`.
    public static func parse(_ url: URL) -> DeepLinkAction? {
        guard url.scheme?.lowercased() == scheme, var rest = url.absoluteString.split(separator: ":", maxSplits: 1).dropFirst().first.map(String.init) else {
            return nil
        }
        if rest.hasPrefix("//") { rest.removeFirst(2) }
        let queryParts = rest.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let path = String(queryParts[0]).split(separator: "/").map(String.init)
        var query: [String: String] = [:]
        if queryParts.count > 1, let items = URLComponents(string: "x://x?\(queryParts[1])")?.queryItems { for i in items { query[i.name] = i.value ?? "" } }
        guard path.count >= 1 else { return nil }
        let target = path[0].lowercased()
        let command = path.count > 1 ? path[1] : ""
        switch target {
        case "monitor":
            switch command {
            case "", "selectAndZoomChart": return .monitor(.chart)
            case "showStalledConnections": return .monitor(.stalled)
            case "showTotalTrafficLast24Hours": return .monitor(.totalTraffic24h)
            case "showSentTrafficLast24Hours": return .monitor(.sentTraffic24h)
            case "showReceivedTrafficLast24Hours": return .monitor(.receivedTraffic24h)
            case "showDeniedConnectionsWithinLast24Hours": return .monitor(.denied24h)
            default: return .unsupported("monitor/\(command)")
            }
        case "configuration":
            switch command {
            case "show-rules":
                let disabled = (query["showDisabled"] ?? "").uppercased() == "YES"
                switch query["filter"] ?? "" {
                case "", "all": return .rules(.all, showDisabled: disabled)
                case "denied": return .rules(.denied, showDisabled: disabled)
                case "unapproved": return .rules(.unapproved, showDisabled: disabled)
                case "allBlocklists": return .rules(.all, showDisabled: disabled)
                case "suggestedAlertTimeout": return .rules(.suggestion(.alertTimeout), showDisabled: disabled)
                case "suggestedExpired": return .rules(.suggestion(.expiredTemporary), showDisabled: disabled)
                case let other: return .unsupported(tr("filter %@", other))
                }
            case "show-profile": return query["name"].map { .profile(name: $0) } ?? .unsupported(tr("%@ without a name", command))
            case "show-group": return query["ruleGroupURLDigest"].map { .group(digest: $0) } ?? .unsupported(tr("%@ without a digest", command))
            case "open-settings": return .settings(query["id"].flatMap(SettingsPane.fromLink))
            case "show-welcomeScreen": return .welcome
            case "subscribe-rules", "add-rules":
                guard let text = query["url"], let u = URL(string: text), u.scheme?.lowercased() == "https", u.host?.isEmpty == false, u.user == nil,
                    u.password == nil, u.fragment == nil
                else { return .unsupported(tr("%@ needs an https address", command)) }
                return command == "subscribe-rules" ? .subscribe(url: u) : .importRules(url: u)
            default: return .unsupported("configuration/\(command)")
            }
        default: return .unsupported(target)
        }
    }
}
