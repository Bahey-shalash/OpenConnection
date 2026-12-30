import Foundation
import PolicyCore

/// What the person answered about networks no profile is linked to: turn the profile off there, or leave it alone. The app writes the list
/// (`settings.profiles.rememberedNetworks`), the service acts on it at each join, before the setting for unknown networks. A network that is
/// to turn a profile on is not here: it is linked to that profile (`Profile.networks`).
public struct RememberedNetworks: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public var network: NetworkMatch
        /// `deactivate` or `nothing`.
        public var action: UnknownNetworkSetting
    }
    /// The oldest answer goes when another one comes.
    public static let limit = 100
    /// Oldest first.
    public private(set) var entries: [Entry] = []
    public init() {}

    /// Reads a plain list. An entry this build cannot read, or could not act on, costs only itself.
    public init(from decoder: any Decoder) throws {
        struct Readable: Decodable {
            let entry: Entry?
            init(from decoder: any Decoder) { entry = try? Entry(from: decoder) }
        }
        let read = try decoder.singleValueContainer().decode([Readable].self).compactMap(\.entry)
        entries = read.filter { Self.isUsable($0) }.suffix(Self.limit)
    }
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(entries)
    }
    /// From the settings object the service parses; empty when the key is missing or holds something else.
    init(settingsValue: Any?) {
        guard let list = settingsValue as? [Any], let data = try? JSONSerialization.data(withJSONObject: list),
            let read = try? JSONDecoder().decode(Self.self, from: data)
        else { return }
        self = read
    }

    /// Replaces an earlier answer for the same network. A network without anything to know it by is not remembered. An older entry that may mean
    /// `current`, where the person gave this answer, goes when it held the same answer: the new one completes it.
    public mutating func remember(_ action: UnknownNetworkSetting, on network: NetworkMatch, confirming current: NetworkContext? = nil) {
        let entry = Entry(network: network, action: action)
        guard Self.isUsable(entry) else { return }
        forget(network)
        if let current { entries.removeAll { $0.action == action && $0.network.mayMean(current) } }
        entries = (entries + [entry]).suffix(Self.limit)
    }
    public mutating func forget(_ network: NetworkMatch) { entries.removeAll { $0.network == network } }

    /// What was answered for this network. It is matched like the networks of a profile, by asking for the profile among one per answer.
    public func action(for network: NetworkContext) -> UnknownNetworkSetting? {
        guard !entries.isEmpty else { return nil }
        let candidates = entries.enumerated().map { Profile(id: String($0.offset), name: "", networks: [$0.element.network]) }
        let match = Configuration(policy: Policy(rules: []), profiles: candidates).automaticProfile(for: network)
        return match.flatMap { Int($0.id) }.map { entries[$0].action }
    }

    /// Whether an answer from before routers were told apart may be about this network (`NetworkMatch.mayMean`).
    public func mayMean(_ network: NetworkContext) -> Bool { entries.contains { $0.network.mayMean(network) } }

    private static func isUsable(_ entry: Entry) -> Bool {
        entry.network != NetworkMatch() && (entry.action == .deactivate || entry.action == .nothing)
    }
}
