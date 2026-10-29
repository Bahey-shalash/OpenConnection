import Foundation

/// The URL rules of the update path: HTTPS only, and optionally only the hosts the configuration allows.
public enum URLPolicy {
    public static func requireHTTPS(_ url: URL) throws {
        guard url.scheme?.lowercased() == "https", url.host?.isEmpty == false else {
            throw UpdateError.insecureURL(url.absoluteString)
        }
    }
    public static func requireAllowed(_ url: URL, hosts: Set<String>) throws {
        try requireHTTPS(url)
        if !hosts.isEmpty, !hosts.contains(url.host!.lowercased()) { throw UpdateError.disallowedHost(url.host!) }
    }
}
