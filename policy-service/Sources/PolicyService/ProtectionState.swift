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
    private let strictness: Int
    /// The least strict of the mode now and those a change of network can bring.
    private let loosest: Int
    private let openings: Set<Opening>

    init(_ configuration: Configuration, activeProfileID: String?, settings: ServiceSettings, at now: Date) throws {
        let reachable = Self.automaticTargets(configuration, settings)
        strictness = Self.strictness(configuration, activeProfileID)
        loosest = reachable.map { Self.strictness(configuration, $0) }.reduce(strictness, min)
        let groups = configuration.policy.groups ?? []
        var found = Set<Opening>()
        for rule in configuration.policy.rules where Self.isWide(rule) {
            let reasons = RuleActivity.inactiveReasons(of: rule, groups: groups, activeProfileID: activeProfileID, at: now)
            // The owner would have to switch it on first.
            if reasons.contains(.ruleDisabled) || reasons.contains(.groupDisabled) { continue }
            let written = try WireCoding.encoder.encode(rule)
            // One that waits in another profile opens as soon as the owner goes there, so it counts already.
            found.insert(Opening(rule: written, reach: .waiting))
            let places = reachable.map { RuleActivity.inactiveReasons(of: rule, groups: groups, activeProfileID: $0, at: now) }
            if Self.isInForce(reasons) { found.insert(Opening(rule: written, reach: .now)) }
            if Self.isInForce(reasons) || places.contains(where: Self.isInForce) { found.insert(Opening(rule: written, reach: .byItself)) }
        }
        openings = found
    }

    func opensMore(than other: ProtectionState) -> Bool {
        strictness < other.strictness || loosest < other.loosest || !openings.isSubset(of: other.openings)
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
    /// under (`com`, `co.uk`) is none either.
    private static func isWide(_ rule: Rule) -> Bool {
        guard rule.action == .allow, rule.process?.path == nil, rule.process?.codeIdentifier == nil else { return false }
        guard let destination = rule.destination else { return true }
        switch destination.kind {
        case .host: return false
        case .ip: return destination.allValues.contains { $0.contains("-") || $0.contains("/") }
        case .domain:
            let names = destination.allValues.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
            return names.contains { !$0.contains(".") || PublicSuffixList.bundled?.isPublicSuffix($0) == true }
        case .any, .cidr, .localNetwork, .multicast, .broadcast, .bonjour: return true
        }
    }
}
