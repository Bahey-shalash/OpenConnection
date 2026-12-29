import Foundation
import PolicyCore
import PolicyWire

/// The names behind a name (CNAME), as the last answer that passed the DNS proxy gave them, for each user. `explain` reads them, because the
/// service never looks a name up itself. In memory only, and one user's lookups are never told to another.
struct ObservedAliases {
    /// As long as the service counts an answer (`NameConfirmations`).
    static let lifetime = NameConfirmations.lifetime
    static let maximumEntries = 4_096

    private struct Key: Hashable { let userID: UInt32, name: String }
    private var chains: [Key: (names: [String], seen: Date)] = [:]

    mutating func record(_ aliases: [String], of name: String, userID: UInt32, at now: Date) {
        guard !aliases.isEmpty, let name = HostnameNormalizer.aceName(name, trailingDot: .stripOne) else { return }
        chains[Key(userID: userID, name: name)] = (aliases, now)
        guard chains.count > Self.maximumEntries else { return }
        // Room for a quarter at once, the oldest first, so a full table is not sorted for every answer.
        for (key, _) in chains.sorted(by: { $0.value.seen < $1.value.seen }).prefix(chains.count - Self.maximumEntries * 3 / 4) {
            chains.removeValue(forKey: key)
        }
    }
    /// nil when no answer with other names was seen: the name has none, or was not looked up lately.
    func aliases(of name: String, userID: UInt32, now: Date) -> [String]? {
        guard let name = HostnameNormalizer.aceName(name, trailingDot: .stripOne), let chain = chains[Key(userID: userID, name: name)],
            now.timeIntervalSince(chain.seen) < Self.lifetime
        else { return nil }
        return chain.names
    }
}
