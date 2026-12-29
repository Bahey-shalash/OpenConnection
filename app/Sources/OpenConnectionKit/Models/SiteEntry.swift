import Foundation
import PolicyCore

/// The server a person means by what they typed or pasted into "Site to block": `ads.example.com`, `https://ads.example.com/x?y` or an address.
enum SiteEntry {
    static func host(in text: String) -> String? {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if IPAddressSyntax.isValid(typed) { return typed }
        guard !typed.isEmpty, !typed.contains(where: \.isWhitespace) else { return nil }
        let address = typed.contains("://") ? typed : "https://" + typed
        guard let host = URL(string: address)?.host(percentEncoded: false)?.trimmingCharacters(in: CharacterSet(charactersIn: ".")) else { return nil }
        if IPAddressSyntax.isValid(host) { return host }
        // A single word is no site: blocking "com" would block most of the web.
        return host.contains(".") ? host : nil
    }
}
