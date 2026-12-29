import Foundation
import PolicyCore
import PolicyWire

/// How much a configuration lets through as a whole: its mode and the rules that open more than one server to every program. A program that
/// may change rules is held against it after each change, so the way a change is made (a rule, a group switched on, another profile)
/// makes no difference.
struct ProtectionState {
    /// One wide rule, as it is written, and whether the active profile has it in force.
    private struct Opening: Hashable {
        var rule: Data
        var inForce: Bool
    }
    private let strictness: Int
    private let openings: Set<Opening>

    init(_ configuration: Configuration, activeProfileID: String?, at now: Date) throws {
        strictness =
            switch ConfigurationProjection.effectiveMode(configuration: configuration, activeProfileID: activeProfileID) {
            case .silentAllow: 0
            case .interactive: 1
            case .silentDeny: 2
            }
        let groups = configuration.policy.groups ?? []
        var found = Set<Opening>()
        for rule in configuration.policy.rules where Self.isWide(rule) {
            let reasons = RuleActivity.inactiveReasons(of: rule, groups: groups, activeProfileID: activeProfileID, at: now)
            // The owner would have to switch it on first.
            if reasons.contains(.ruleDisabled) || reasons.contains(.groupDisabled) { continue }
            let written = try WireCoding.encoder.encode(rule)
            // One that waits in another profile opens as soon as the owner goes there, so it counts already.
            found.insert(Opening(rule: written, inForce: false))
            if !reasons.contains(.profileNotActive), !reasons.contains(.groupOffInActiveProfile) { found.insert(Opening(rule: written, inForce: true)) }
        }
        openings = found
    }

    func opensMore(than other: ProtectionState) -> Bool { strictness < other.strictness || !openings.isSubset(of: other.openings) }

    /// It allows, names no program, and names no server by name or address. A name without a dot is a whole top-level domain.
    private static func isWide(_ rule: Rule) -> Bool {
        guard rule.action == .allow, rule.process?.path == nil, rule.process?.codeIdentifier == nil else { return false }
        guard let destination = rule.destination else { return true }
        switch destination.kind {
        case .host, .ip: return false
        case .domain: return destination.allValues.contains { !$0.trimmingCharacters(in: CharacterSet(charactersIn: ".")).contains(".") }
        case .any, .cidr, .localNetwork, .multicast, .broadcast, .bonjour: return true
        }
    }
}
