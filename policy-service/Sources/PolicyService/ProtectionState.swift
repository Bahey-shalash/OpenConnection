import Foundation
import PolicyCore
import PolicyWire
import TrafficStats

/// How much a configuration lets through as a whole: its mode and the rules that open more than one server to every program, now and in the
/// profiles the network can switch to. A program that may change rules or settings is held against it after each change, so the way a change
/// is made (a rule, a group switched on, another profile) makes no difference.
struct ProtectionState {
    /// One wide rule, as it is written, and what it takes to be in force: the owner choosing its profile, at most a change of network, or
    /// nothing.
    private struct Opening: Hashable {
        enum Reach { case waiting, byItself, now }
        var rule: Data
        var reach: Reach
    }
    /// What the network decides by itself, nil while automatic switching is off.
    private struct Switching: Equatable {
        struct Link: Equatable {
            var id: String
            var networks: [NetworkMatch]
            var priority: Int
        }
        var links: [Link]
        var unknownNetwork: UnknownNetworkSetting
        var unknownNetworkProfileID: String?
        var remembered: RememberedNetworks

        init?(_ configuration: Configuration, _ settings: ServiceSettings) {
            guard settings.automaticProfileSwitching else { return nil }
            links = configuration.profiles.filter { !$0.networks.isEmpty }.map { Link(id: $0.id, networks: $0.networks, priority: $0.priority) }
            unknownNetwork = settings.unknownNetwork
            unknownNetworkProfileID = settings.unknownNetworkProfileID
            remembered = settings.rememberedNetworks
        }
    }
    /// How much is open with one profile, or none, active.
    private struct Openness: Hashable {
        var strictness: Int
        var wideRules = Set<Data>()
        func isLooser(than other: Openness) -> Bool { strictness < other.strictness || !wideRules.isSubset(of: other.wideRules) }
    }
    private let strictness: Int
    /// The least strict of the mode now and those a change of network can bring.
    private let loosest: Int
    private let openings: Set<Opening>
    private let switching: Switching?
    /// Now, and with each profile the network can bring.
    private let outcomes: Set<Openness>

    init(_ configuration: Configuration, activeProfileID: String?, settings: ServiceSettings, at now: Date) throws {
        let reachable = Self.automaticTargets(configuration, settings)
        strictness = Self.strictness(configuration, activeProfileID)
        loosest = reachable.map { Self.strictness(configuration, $0) }.reduce(strictness, min)
        switching = Switching(configuration, settings)
        var possible = ([activeProfileID] + reachable).map { Openness(strictness: Self.strictness(configuration, $0)) }
        let groups = configuration.policy.groups ?? []
        var found = Set<Opening>()
        for rule in configuration.policy.rules.individual where Self.isWide(rule) {
            let reasons = RuleActivity.inactiveReasons(of: rule, groups: groups, activeProfileID: activeProfileID, at: now)
            // The owner would have to switch it on first.
            if reasons.contains(.ruleDisabled) || reasons.contains(.groupDisabled) { continue }
            let written = try WireCoding.encoder.encode(rule)
            // One that waits in another profile opens as soon as the owner goes there, so it counts already.
            found.insert(Opening(rule: written, reach: .waiting))
            let places = reachable.map { RuleActivity.inactiveReasons(of: rule, groups: groups, activeProfileID: $0, at: now) }
            for (index, reasons) in ([reasons] + places).enumerated() where Self.isInForce(reasons) { possible[index].wideRules.insert(written) }
            if Self.isInForce(reasons) { found.insert(Opening(rule: written, reach: .now)) }
            if Self.isInForce(reasons) || places.contains(where: Self.isInForce) { found.insert(Opening(rule: written, reach: .byItself)) }
        }
        openings = found
        outcomes = Set(possible)
    }

    func opensMore(than other: ProtectionState) -> Bool {
        strictness < other.strictness || loosest < other.loosest || !openings.isSubset(of: other.openings) || switchesToMore(than: other)
    }
    /// Another network can bring another profile now, and one of those that can come opens more than one that came before. Which network the Mac
    /// joins next is not known, so this counts even when the more open profile was already within reach.
    private func switchesToMore(than other: ProtectionState) -> Bool {
        switching != other.switching && outcomes.contains { now in other.outcomes.contains { now.isLooser(than: $0) } }
    }

    private static func strictness(_ configuration: Configuration, _ profileID: String?) -> Int {
        switch ConfigurationProjection.effectiveMode(configuration: configuration, activeProfileID: profileID) {
        case .silentAllow: 0
        case .interactive: 1
        case .silentDeny: 2
        }
    }
    private static func isInForce(_ reasons: [RuleActivity.InactiveReason]) -> Bool {
        !reasons.contains(.profileNotActive) && !reasons.contains(.groupOffInActiveProfile)
    }

    /// The profiles, or none, that a change of network can bring without anybody choosing them (`ActiveProfileTracker.plan`).
    private static func automaticTargets(_ configuration: Configuration, _ settings: ServiceSettings) -> [String?] {
        guard settings.automaticProfileSwitching else { return [] }
        var targets: [String?] = configuration.profiles.filter { !$0.networks.isEmpty }.map(\.id)
        let answers = [settings.unknownNetwork] + settings.rememberedNetworks.entries.map(\.action)
        if answers.contains(.deactivate) { targets.append(nil) }
        if answers.contains(.activate), let id = settings.unknownNetworkProfileID, configuration.profiles.contains(where: { $0.id == id }) {
            targets.append(id)
        }
        return targets
    }

    /// It allows, names no program, and names no server by name or address. A range of addresses is no server, and a name anyone can register
    /// under (`com`, `co.uk`) is none either. A rule that only presents connections (`Rule.presentation`) allows none.
    private static func isWide(_ rule: Rule) -> Bool {
        guard rule.action == .allow, rule.presentation == nil, rule.process?.path == nil, rule.process?.codeIdentifier == nil else { return false }
        guard let destination = rule.destination else { return true }
        switch destination.kind {
        case .host: return false
        case .ip: return destination.allValues.contains { $0.contains("-") || $0.contains("/") }
        case .domain:
            return destination.allValues.contains { written in
                // Written as the matcher reads it: "CO.UK" and an international name mean the same as their plain form.
                guard let name = HostnameNormalizer.aceName(written.trimmingCharacters(in: CharacterSet(charactersIn: "."))) else { return true }
                return !name.contains(".") || PublicSuffixList.bundled?.isPublicSuffix(name) == true
            }
        case .any, .cidr, .localNetwork, .multicast, .broadcast, .bonjour: return true
        }
    }
}
