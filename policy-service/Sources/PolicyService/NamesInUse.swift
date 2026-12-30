import Foundation

/// The site names macOS reported for each running program's connections. macOS forgets the name of an address about 45 seconds after the
/// lookup, so a program that looked a site up once and connects again later arrives with the bare address.
struct NamesInUse {
    /// Who connects: the program, and the tool or service that works for it. The pair, because one tool can work for many programs.
    struct User: Hashable {
        let process: String?
        let helper: String?
    }
    static let maximumUsers = 1_024
    /// The most names kept for one program, the ones reported last.
    static let maximumNames = 128

    private struct Entry {
        var names: [String: Date] = [:]
        var last: Date
    }
    private var entries: [User: Entry] = [:]

    mutating func record(_ name: String, by user: User, at now: Date) {
        guard user.process != nil else { return }
        entries[user, default: Entry(last: now)].names[name] = now
        entries[user]?.last = now
        // A quarter goes at once, the oldest first, so a full table is not sorted for every connection.
        if let names = entries[user]?.names, names.count > Self.maximumNames {
            entries[user]?.names = Dictionary(uniqueKeysWithValues: names.sorted { $0.value > $1.value }.prefix(Self.maximumNames * 3 / 4).map { ($0, $1) })
        }
        if entries.count > Self.maximumUsers {
            for (old, _) in entries.sorted(by: { $0.value.last < $1.value.last }).prefix(entries.count - Self.maximumUsers * 3 / 4) { entries[old] = nil }
        }
    }

    /// The names of the last day, in no order. Whether one leads to an address is for `NameConfirmations` to say.
    func names(by user: User, now: Date) -> [String] {
        entries[user]?.names.filter { now.timeIntervalSince($0.value) < NameConfirmations.lifetime }.map(\.key) ?? []
    }
}
