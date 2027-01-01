import Foundation
import PolicyCore

extension PresentationKind {
    /// What the list shows where a rule that decides has its decision.
    var symbol: String {
        switch self {
        case .notify: "bell"
        case .playSound: "speaker.wave.2"
        case .hideFromMonitor: "eye.slash"
        }
    }
    /// Why the editor shows no decision.
    var explanation: String {
        switch self {
        case .notify: tr("This rule only shows a notification. It allows and blocks nothing until you choose a decision.")
        case .playSound: tr("This rule only plays a sound. It allows and blocks nothing until you choose a decision.")
        case .hideFromMonitor: tr("This rule only leaves connections out of the Map. It allows and blocks nothing until you choose a decision.")
        }
    }
}

extension Rule {
    /// The notes as a person reads them.
    var shownNotes: String? { notes?.replacingOccurrences(of: RuleRepository.alertTimeoutMarker, with: RuleRepository.shownTimeoutMarker) }
}

/// A rule in plain words: "Block connections to example.com on port 443".
public enum RuleSummary {
    public static func processName(_ pattern: IdentityPattern?) -> String {
        guard let pattern else { return tr("Any app") }
        if let path = pattern.path {
            let name = (path as NSString).lastPathComponent
            return name.hasSuffix(".app") ? AppName.of(path) : AppName.ofProcess(path)
        }
        if let id = pattern.codeIdentifier { return KnownPrograms.shared.path(of: pattern).map(AppName.of) ?? id }
        if pattern.requireTrustedSignature == true { return tr("Any trusted app") }
        return tr("Any app")
    }
    public static func destinationText(_ destination: Destination?) -> String {
        guard let destination else { return tr("any site") }
        let values = destination.values ?? destination.value.map { [$0] } ?? []
        let joined = values.count > 2 ? tr("%@ and %lld more", values[0], values.count - 1) : values.joined(separator: ", ")
        switch destination.kind {
        case .any: return tr("any site")
        case .host, .ip: return joined
        case .domain: return tr("%@ and everything under it", joined)
        case .cidr: return tr("addresses in %@", joined)
        case .localNetwork: return tr("devices on the local network")
        case .multicast: return tr("multicast addresses")
        case .broadcast: return tr("broadcast addresses")
        case .bonjour: return tr("Bonjour names")
        }
    }
    public static func describe(_ rule: Rule) -> String {
        var what = connections(rule)
        let ports = RuleDraft.formatPorts(rule.ports)
        let one = rule.ports?.count == 1 && rule.ports?.first.map { $0.lower == $0.upper } == true
        if !ports.isEmpty { what += " " + (one ? tr("on port %@", ports) : tr("on ports %@", ports)) }
        if let via = rule.helper { what += " " + tr("via %@", processName(via)) }
        if let p = rule.protocolNumber { what += " " + tr("(IP protocol %@)", String(p)) }
        let sentence =
            switch (rule.presentation, rule.action) {
            case (.notify, _): tr("Show a notification for %@", what)
            case (.playSound, _): tr("Play a sound for %@", what)
            case (.hideFromMonitor, _): tr("Leave %@ out of the Map", what)
            case (nil, .allow): tr("Allow %@", what)
            case (nil, .deny): tr("Block %@", what)
            case (nil, .ask): tr("Ask about %@", what)
            }
        // German puts the connections first and the verb last.
        return sentence.prefix(1).uppercased() + sentence.dropFirst()
    }
    /// The connections a rule is about, without its ports: "all outgoing connections", "TCP connections to example.com".
    private static func connections(_ rule: Rule) -> String {
        let named = rule.transport == .other ? nil : rule.transport  // its number follows at the end
        let kind = named.map { tr("%@ connections", $0.rawValue.uppercased()) } ?? tr("connections")
        guard let destination = rule.destination, destination.kind != .any else {
            switch rule.direction {
            case .some(.incoming): return tr("all incoming %@", kind)
            case .some(.outgoing): return tr("all outgoing %@", kind)
            case .none: return tr("all %@", kind)
            }
        }
        let place = destinationText(destination)
        switch rule.direction {
        case .some(.incoming): return tr("%@ from %@", kind, place)
        case .some(.outgoing): return tr("%@ to %@", kind, place)
        case .none: return tr("%@ to and from %@", kind, place)
        }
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
