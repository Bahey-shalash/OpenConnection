import Foundation
import PolicyCore

/// The server a person means by what they typed or pasted into "Site to block": `ads.example.com`, `https://ads.example.com/x?y` or an address.
enum SiteEntry {
    static func host(in text: String) -> String? {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if IPAddressSyntax.isValid(typed) { return typed }
        // Taken for a web address, 10.0.0.0/8 would be the one address 10.0.0.0.
        guard !typed.isEmpty, !isRange(typed), !typed.contains(where: \.isWhitespace) else { return nil }
        let address = typed.contains("://") ? typed : "https://" + typed
        guard let host = URL(string: address)?.host(percentEncoded: false)?.trimmingCharacters(in: CharacterSet(charactersIn: ".")) else { return nil }
        if IPAddressSyntax.isValid(host) { return host }
        // A single word is no site: blocking "com" would block most of the web.
        return host.contains(".") ? host : nil
    }

    /// A range of addresses, like 10.0.0.0/8, 10.0.0.0/255.0.0.0, 2001:db8::/32, [2001:db8::]/32 or 10.0.0.1-10.0.0.9.
    static func isRange(_ text: String) -> Bool {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        func isAddress(_ part: Substring) -> Bool {
            let isBracketed = part.hasPrefix("[") && part.hasSuffix("]")
            return IPAddressSyntax.isValid(String(isBracketed ? part.dropFirst().dropLast() : part))
        }
        let masked = typed.split(separator: "/", omittingEmptySubsequences: false)
        // Behind a web address stands a page, which is neither a number nor an address.
        if masked.count == 2, isAddress(masked[0]) { return UInt8(masked[1]) != nil || isAddress(masked[1]) }
        let ends = typed.split(separator: "-", omittingEmptySubsequences: false)
        return ends.count == 2 && ends.allSatisfy(isAddress)
    }

    /// What was pasted may name several sites, with line ends, commas or spaces between them. `others` names what is no site.
    static func several(in text: String) -> (hosts: [String], others: [String]) {
        var hosts: [String] = []
        var others: [String] = []
        for part in text.split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == ";" }).map(String.init) {
            if let host = host(in: part) {
                if !hosts.contains(host) { hosts.append(host) }
            } else {
                others.append(part)
            }
        }
        return (hosts, others)
    }

    /// The sites to block when somebody names `host`: "www.yelp.com" is how people write yelp.com, and blocking only the first would leave the
    /// phone version and everything else of it open. Not where that would block other people's sites too (`www.gov.uk`).
    static func toBlock(_ host: String) -> String {
        guard host.hasPrefix("www."), case let site = String(host.dropFirst(4)), RegistrableDomain.of(site) != nil else { return host }
        return site
    }
    /// `several` for "Site to block".
    static func severalToBlock(in text: String) -> (hosts: [String], others: [String]) {
        let (hosts, others) = several(in: text)
        var sites: [String] = []
        for site in hosts.map(toBlock) where !sites.contains(site) { sites.append(site) }
        return (sites, others)
    }

    /// What to say beside the field while the person types; nil when "Block" would do what it says. `covering` names the site that already
    /// blocks a host.
    static func problem(in text: String, covering: (String) -> String?) -> String? {
        let (hosts, others) = severalToBlock(in: text)
        if hosts.isEmpty, others.count == 1, isRange(others[0]) {
            return tr("%@ is a range of addresses, not a site. A rule on the Rules page can block an IP range.", others[0])
        }
        if !others.isEmpty {
            return hosts.isEmpty && others.count == 1
                ? tr("Enter a site with a dot in it, like example.com.") : tr("Not a site: %@", others.joined(separator: ", "))
        }
        guard let host = hosts.first, hosts.allSatisfy({ covering($0) != nil }) else { return nil }
        if hosts.count > 1 { return tr("All of these are blocked already.") }
        let by = covering(host) ?? host
        return by == host ? tr("%@ is already blocked.", host) : tr("%@ is already blocked, because %@ is.", host, by)
    }
}
