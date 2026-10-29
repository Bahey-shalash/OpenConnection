import Foundation
import PolicyCore

/// Human-readable one-line descriptions of rules. Original wording.
public enum RuleSummary {
    public static func processName(_ pattern: IdentityPattern?) -> String {
        guard let pattern else { return tr("Any Process") }
        if let path = pattern.path { return (path as NSString).lastPathComponent }
        if let id = pattern.codeIdentifier { return id }
        if pattern.requireTrustedSignature == true { return tr("Any Trusted Process") }
        return tr("Any Process")
    }
    public static func destinationText(_ destination: Destination?) -> String {
        guard let destination else { return "any server" }
        let values = destination.values ?? destination.value.map { [$0] } ?? []
        let joined = values.count > 2 ? "\(values[0]) and \(values.count - 1) more" : values.joined(separator: ", ")
        switch destination.kind {
        case .any: return "any server"
        case .host: return "host \(joined)"
        case .domain: return "domain \(joined)"
        case .ip: return "address \(joined)"
        case .cidr: return "range \(joined)"
        case .localNetwork: return "the local network"
        case .multicast: return "multicast addresses"
        case .broadcast: return "broadcast addresses"
        case .bonjour: return "Bonjour names"
        }
    }
    public static func describe(_ rule: Rule) -> String {
        var parts = [rule.action == .ask ? "ask about" : rule.action.rawValue]
        switch rule.direction {
        case .some(.incoming): parts.append("incoming")
        case .some(.outgoing): parts.append("outgoing")
        case .none: parts.append("any-direction")
        }
        parts.append(rule.transport.map { "\($0.rawValue.uppercased()) connections" } ?? "connections")
        parts.append(rule.direction == .incoming ? "from" : "to")
        parts.append(destinationText(rule.destination))
        let ports = RuleDraft.formatPorts(rule.ports)
        if !ports.isEmpty { parts.append("on port \(ports)") }
        if let via = rule.helper { parts.append("via \(processName(via))") }
        if let p = rule.protocolNumber { parts.append("(IP protocol \(p))") }
        return parts.joined(separator: " ")
    }
    public static func lifetimeText(_ lifetime: Lifetime?, now: Date) -> String? {
        guard let lifetime else { return nil }
        switch lifetime.kind {
        case .forever: return nil
        case .once: return "Once"
        case .untilDate:
            guard let deadline = lifetime.deadline else { return "Until date" }
            if lifetime.hasExpired(at: now) { return "Expired" }
            let f = RelativeDateTimeFormatter()
            f.unitsStyle = .short
            return "Expires " + f.localizedString(for: deadline, relativeTo: now)
        case .untilProcessExit: return "Until quit"
        case .untilLogout: return "Until logout"
        case .untilRestart: return "Until restart"
        case .untilLogin: return "Until login"
        }
    }
}
