import Foundation
import PolicyCore
import PolicyWire

/// A well-known public list offered as a one-click subscription. Nothing is downloaded until the person says so.
public struct SuggestedSubscription: Identifiable, Equatable, Sendable {
    /// What a list is for. The offers are sorted by it.
    public enum Purpose: CaseIterable, Sendable {
        case ads, dangers, makers, detours
        public var title: String {
            switch self {
            case .ads: tr("Ads and Trackers")
            case .dangers: tr("Malware, Phishing and Scams")
            case .makers: tr("Telemetry of One Maker")
            case .detours: tr("Ways Around the Blocking")
            }
        }
    }
    public let id: String
    public let purpose: Purpose
    public let name: String
    public let summary: String
    public let url: String
    /// Services that forward the links people click: X, newsletters and mails. These lists name them because they count clicks, and without them
    /// the links would lead nowhere.
    public var letsThrough: [String] = []
}

extension BuiltInBlocklists {
    private static let linkServices = ["t.co", "rs6.net", "awstrack.me"]
    /// HaGeZi's own mirror. The lists left GitHub in 2026.
    private static let hagezi = "https://gitlab.com/hagezi/mirror/-/raw/main/dns-blocklists/wildcard/"

    /// The list behind "Block ads too" in the welcome: the one Pi-hole starts with.
    public static let adList = SuggestedSubscription(
        id: "stevenblack", purpose: .ads, name: "StevenBlack Ads and Trackers", summary: "The list Pi-hole starts with. About 85,000 sites.",
        url: "https://raw.githubusercontent.com/StevenBlack/hosts/master/hosts", letsThrough: linkServices)

    public static let suggestedSubscriptions: [SuggestedSubscription] = [
        adList,
        SuggestedSubscription(
            id: "oisd-small", purpose: .ads, name: "OISD Small", summary: "Made not to break websites. About 71,000 sites.",
            url: "https://small.oisd.nl/domainswild2"),
        SuggestedSubscription(
            id: "hagezi-multi", purpose: .ads, name: "HaGeZi Multi", summary: "Blocks the most and needs the most memory. About 200,000 sites.",
            url: hagezi + "multi-onlydomains.txt"),
        SuggestedSubscription(
            id: "peter-lowe", purpose: .ads, name: "Peter Lowe's Ad and Tracking List", summary: "Small and long-running. About 3,500 sites.",
            url: "https://pgl.yoyo.org/adservers/serverlist.php?hostformat=nohtml&showintro=0&mimetype=plaintext", letsThrough: linkServices),
        SuggestedSubscription(
            id: "hagezi-threats", purpose: .dangers, name: "HaGeZi Threats", summary: "Malware, phishing and spying. About 130,000 sites.",
            url: hagezi + "tif.mini-onlydomains.txt"),
        SuggestedSubscription(
            id: "phishing-army", purpose: .dangers, name: "Phishing Army", summary: "Websites that steal passwords. About 147,000 sites.",
            url: "https://phishing.army/download/phishing_army_blocklist.txt"),
        SuggestedSubscription(
            id: "hagezi-fake", purpose: .dangers, name: "HaGeZi Fake Shops", summary: "Fake shops, scams and hidden subscriptions. About 10,000 sites.",
            url: hagezi + "fake-onlydomains.txt"),
        SuggestedSubscription(
            id: "hagezi-apple", purpose: .makers, name: "HaGeZi Apple Native Tracker", summary: "Apple device telemetry, maintained by HaGeZi.",
            url: hagezi + "native.apple-onlydomains.txt"),
        SuggestedSubscription(
            id: "hagezi-microsoft", purpose: .makers, name: "HaGeZi Windows/Office Native Tracker", summary: "Microsoft telemetry, maintained by HaGeZi.",
            url: hagezi + "native.winoffice-onlydomains.txt"),
        SuggestedSubscription(
            id: "hagezi-amazon", purpose: .makers, name: "HaGeZi Amazon Native Tracker", summary: "Amazon device and app telemetry, maintained by HaGeZi.",
            url: hagezi + "native.amazon-onlydomains.txt"),
        SuggestedSubscription(
            id: "hagezi-doh", purpose: .detours, name: "HaGeZi Encrypted DNS",
            summary: "Stops apps that look names up on their own to get past the blocking. Also stops iCloud Private Relay.",
            url: hagezi + "doh-onlydomains.txt")
    ]
    static func suggestions(for purpose: SuggestedSubscription.Purpose) -> [SuggestedSubscription] { suggestedSubscriptions.filter { $0.purpose == purpose } }
}

extension RuleRepository {
    /// A name that no group has yet: `wanted`, or `wanted` with a number.
    func freeName(_ wanted: String) -> String {
        var name = wanted
        var number = 2
        while groupMetadata.values.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            name = "\(wanted) \(number)"
            number += 1
        }
        return name
    }
    /// This public list was added already. The service may have one that the app has no note of, when its answer got lost.
    func has(_ list: SuggestedSubscription) -> Bool {
        groups.contains { groupMetadata[$0.id]?.subscriptionURL == list.url }
            || (link as? ConfigurationMirror)?.status.subscriptions.contains { $0.descriptor.url == list.url } == true
    }
}

extension ConfigurationMirror {
    /// Adds an offered list. Its name may be taken, by a list that was removed while its entries were kept.
    @discardableResult func add(_ list: SuggestedSubscription) async throws -> SubscriptionInfo {
        try await addSubscription(url: list.url, name: repository.freeName(list.name), kind: .blocklist, interval: .weekly)
    }
    /// Adds the ad list the person ticked in the welcome, once the service is there to download it. A failure keeps the wish for the next time.
    func addWantedAdList() async throws {
        let list = BuiltInBlocklists.adList
        guard repository.settings.general.adListWanted, isRemote, savesSettings, (try? repository.guardEditing()) != nil else { return }
        // Taken back first: the welcome and the service that connects may both ask.
        repository.settings.general.adListWanted = false
        guard !repository.has(list) else { return }
        do { try await add(list) } catch {
            repository.settings.general.adListWanted = true
            throw error
        }
    }
    /// Takes the welcome's ad list away again, with its entries. Without it there is nothing to do.
    func removeAdList() async throws {
        let url = BuiltInBlocklists.adList.url
        guard let added = status.subscriptions.first(where: { $0.descriptor.url == url }) else { return }
        try await removeSubscription(added, deleteRules: true)
    }
    /// Leaves the link services out of a list that names them. The first download may finish at the same moment, and the service then refuses the
    /// change, so it is sent again.
    func letLinksThrough(_ names: [String], inList groupID: String) async throws {
        for _ in 0..<5 {
            for name in names { try repository.allowSite(name, includesSubdomains: true, lists: [groupID]) }
            await flushRemote()
            guard let list = repository.blocklists.first(where: { $0.id == groupID }) else { return }
            if Set(names).isSubset(of: (list.exceptions ?? []).map(\.name)) { return }
        }
    }
}
