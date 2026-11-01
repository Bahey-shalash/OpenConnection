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
        guard let destination else { return tr("any server") }
        let values = destination.values ?? destination.value.map { [$0] } ?? []
        let joined = values.count > 2 ? tr("%@ and %lld more", values[0], values.count - 1) : values.joined(separator: ", ")
        switch destination.kind {
        case .any: return tr("any server")
        case .host: return tr("host %@", joined)
        case .domain: return tr("domain %@", joined)
        case .ip: return tr("address %@", joined)
        case .cidr: return tr("range %@", joined)
        case .localNetwork: return tr("the local network")
        case .multicast: return tr("multicast addresses")
        case .broadcast: return tr("broadcast addresses")
        case .bonjour: return tr("Bonjour names")
        }
    }
    public static func describe(_ rule: Rule) -> String {
        var parts = [rule.action == .ask ? tr("ask about") : tr(rule.action.rawValue)]
        switch rule.direction {
        case .some(.incoming): parts.append(tr("incoming"))
        case .some(.outgoing): parts.append(tr("outgoing"))
        case .none: parts.append(tr("any-direction"))
        }
        parts.append(rule.transport.map { tr("%@ connections", $0.rawValue.uppercased()) } ?? tr("connections"))
        parts.append(rule.direction == .incoming ? tr("from") : tr("to"))
        parts.append(destinationText(rule.destination))
        let ports = RuleDraft.formatPorts(rule.ports)
        if !ports.isEmpty { parts.append(tr("on port %@", ports)) }
        if let via = rule.helper { parts.append(tr("via %@", processName(via))) }
        if let p = rule.protocolNumber { parts.append(tr("(IP protocol %@)", String(p))) }
        return parts.joined(separator: " ")
    }
    public static func lifetimeText(_ lifetime: Lifetime?, now: Date) -> String? {
        guard let lifetime else { return nil }
        switch lifetime.kind {
        case .forever: return nil
        case .once: return tr("Once")
        case .untilDate:
            guard let deadline = lifetime.deadline else { return tr("Until date") }
            if lifetime.hasExpired(at: now) { return tr("Expired") }
            let f = RelativeDateTimeFormatter()
            f.unitsStyle = .short
            return tr("Expires %@", f.localizedString(for: deadline, relativeTo: now))
        case .untilProcessExit: return tr("Until quit")
        case .untilLogout: return tr("Until logout")
        case .untilRestart: return tr("Until restart")
        case .untilLogin: return tr("Until login")
        }
    }
}
