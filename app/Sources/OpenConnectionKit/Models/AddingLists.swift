import Foundation
import PolicyCore
import PolicyWire

/// What the web address of a list looks like, as far as it can be told without fetching it.
enum ListAddress {
    private static let endings: Set<String> = ["txt", "hosts", "list", "lst", "conf", "dat", "csv"]
    private static let names: Set<String> = ["hosts", "domains", "domainswild", "domainswild2", "blocklist"]

    /// An address a browser would open, from dropped or pasted text. nil for anything else.
    static func web(_ text: String) -> URL? {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty, !typed.contains(where: \.isWhitespace), let url = URL(string: typed),
            ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host()?.isEmpty == false
        else { return nil }
        return url
    }
    /// What was typed into the search field, when it is meant as an address and not as words to look for.
    static func typed(_ text: String) -> String? {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.contains(where: \.isWhitespace) else { return nil }
        if typed.contains("://") { return typed }
        // "example.com/list.txt", pasted without its "https://".
        guard let slash = typed.firstIndex(of: "/"), typed[..<slash].contains("."), web("https://" + typed) != nil else { return nil }
        return "https://" + typed
    }
    /// A file of names rather than a page to read. A plain site is none.
    static func isList(_ url: URL) -> Bool {
        guard web(url.absoluteString) != nil, url.path.count > 1 else { return false }
        if BuiltInBlocklists.suggestedSubscriptions.contains(where: { $0.url == url.absoluteString }) { return true }
        let query = url.query() ?? ""
        return endings.contains(url.pathExtension.lowercased()) || names.contains(url.lastPathComponent.lowercased())
            || url.host()?.hasPrefix("raw.") == true || url.path.contains("/raw/") || query.contains("hostformat") || query.contains("mimetype=text")
    }
    /// What a list from this address is called when the person names none: the suggested list's name, the file's, or the site's.
    static func name(for address: String) -> String {
        if let known = BuiltInBlocklists.suggestedSubscriptions.first(where: { $0.url == address }) { return known.name }
        guard let url = web(address) else { return "" }
        let stem = url.deletingPathExtension().lastPathComponent
        // "hosts" and "list" say nothing about whose list it is.
        let plain = stem.count < 2 || ["list", "download", "raw"].contains(stem.lowercased()) || names.contains(stem.lowercased())
        return plain ? url.host() ?? "" : stem
    }
}

/// The lists the sheet offers, narrowed by what was searched for.
enum ListOffers {
    private static func matches(_ search: String, _ texts: [String]) -> Bool {
        let wanted = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return wanted.isEmpty || texts.contains { $0.localizedCaseInsensitiveContains(wanted) }
    }
    static func builtIn(matching search: String) -> [BuiltInBlocklist] {
        BuiltInBlocklists.catalogue.filter { matches(search, [tr($0.name), tr($0.summary)]) }
    }
    static func suggestions(for purpose: SuggestedSubscription.Purpose, matching search: String) -> [SuggestedSubscription] {
        BuiltInBlocklists.suggestions(for: purpose).filter { matches(search, [$0.name, tr($0.summary), purpose.title]) }
    }
}

/// Adds a list from the web, through the background service or, without it, by fetching it here. Cancelling the task it runs in stops it,
/// and a list that the service had added by then is taken away again.
@MainActor struct ListAdder {
    let mirror: ConfigurationMirror
    let repository: RuleRepository
    let history: ChangeHistory
    let lists: ListDownloader

    /// A name that no group has yet: `wanted`, or `wanted` with a number.
    func freeName(_ wanted: String) -> String {
        var name = wanted
        var number = 2
        while repository.groupMetadata.values.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            name = "\(wanted) \(number)"
            number += 1
        }
        return name
    }

    /// Returns the group of the new list.
    @discardableResult func add(
        url: String, name: String, kind: SubscriptionKindWire = .blocklist, interval: SubscriptionInterval = .weekly, disableNewAllowRules: Bool = true
    ) async throws -> RuleGroup? {
        try Task.checkCancellation()
        return mirror.isRemote
            ? try await subscribe(url: url, name: name, kind: kind, interval: interval, disableNewAllowRules: disableNewAllowRules)
            : try await fetch(url: url, name: name)
    }

    private func subscribe(
        url: String, name: String, kind: SubscriptionKindWire, interval: SubscriptionInterval, disableNewAllowRules: Bool
    ) async throws -> RuleGroup? {
        // A task of its own, which a cancel does not reach: only its answer says whether there is something to take away.
        let info = try await Task {
            try await mirror.addSubscription(url: url, name: name, kind: kind, interval: interval, disableNewAllowRules: disableNewAllowRules)
        }.value
        guard Task.isCancelled else { return repository.groups.first { $0.id == info.descriptor.groupID } }
        await Task {
            do { try await mirror.removeSubscription(info, deleteRules: true) } catch { history.say(errorText(error)) }
        }.value
        throw CancellationError()
    }

    private func fetch(url: String, name: String) async throws -> RuleGroup {
        let valid = try BlocklistParser.validateSubscriptionURL(url.trimmingCharacters(in: .whitespaces))
        // Fetched first, so that the new list and its entries are one step to undo.
        var fetched: Result<Data, Error>?
        // Without a downloader the list stays empty, to be filled from a file; no download is tried.
        if lists.canDownloadLocally {
            do { fetched = .success(try await lists.fetch(url: valid)) } catch { fetched = .failure(error) }
        }
        try Task.checkCancellation()
        return try history.perform(tr("Add Online List")) {
            let group = try repository.addGroup(name: name, kind: .subscribed, isBlocklist: true, subscriptionURL: valid.absoluteString)
            do {
                if let data = try fetched?.get() {
                    _ = try repository.importBlocklist(data, name: name, into: group.id, subscriptionURL: valid.absoluteString)
                }
            } catch {
                repository.updateGroupMetadata(group.id) {
                    $0.lastChecked = repository.now
                    $0.lastError = errorText(error)
                }
            }
            return group
        }
    }
}
