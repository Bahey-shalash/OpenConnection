import Foundation
import PolicyCore
import PolicyWire

/// What the user picked in a connection alert.
public struct AlertChoice: Equatable, Sendable {
    public var scope: AlertScopeKind = .host
    public var lifetime: LifetimeOption = .untilQuit
    public var portDetail: PortDetail = .anyPortAndProtocol
    public var onlyInActiveProfile = false
    /// Free text stored on the new rule.
    public var notes = ""
    public init() {}
    public init(defaults: AppSettings.Alert) {
        scope = defaults.defaultScope
        lifetime = defaults.defaultLifetime
        portDetail = defaults.portDetail
        onlyInActiveProfile = defaults.restrictToActiveProfile
    }
}

/// One selectable scope row in the alert, such as "Only example.com and port 443 TCP".
public struct AlertToken: Identifiable, Equatable, Sendable {
    public let scope: AlertScopeKind
    public let detail: PortDetail
    public let title: String
    /// Variants that show only after pressing D (or when the setting says always).
    public let advanced: Bool
    public var id: String { "\(scope.rawValue)/\(detail.rawValue)" }
}

public enum AlertRuleBuilder {
    // MARK: scope tokens

    /// "port 443 TCP" for TCP and UDP, "ICMP" for protocols without ports, nil for a protocol the rules cannot name.
    static func portPhrase(_ r: AlertRequest) -> String? {
        switch r.transport {
        case .tcp, .udp: r.remotePort.map { tr("port %@ %@", String($0), r.transport.title) } ?? r.transport.title
        case .icmp: r.transport.title
        case .other: nil
        }
    }
    /// The subnet a bare address is widened to: /24 for IPv4 and /64 for IPv6. Nil for a name or an unparsable address.
    public static func subnet(of address: String) -> String? {
        var v4 = in_addr()
        var v6 = in6_addr()
        if inet_pton(AF_INET, address, &v4) == 1 {
            let b = withUnsafeBytes(of: v4) { Array($0) }
            return "\(b[0]).\(b[1]).\(b[2]).0/24"
        }
        if inet_pton(AF_INET6, address, &v6) == 1 {
            var b = withUnsafeBytes(of: v6) { Array($0) }
            for i in 8..<16 { b[i] = 0 }
            var out = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            var copy = in6_addr()
            withUnsafeMutableBytes(of: &copy) { $0.copyBytes(from: b) }
            guard inet_ntop(AF_INET6, &copy, &out, socklen_t(out.count)) != nil else { return nil }
            return String(decoding: out.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self) + "/64"
        }
        return nil
    }

    /// Scope choices as Little Snitch offers them (five kinds): any connection, local network, only this port and protocol,
    /// only this destination, only this destination and port and protocol. "Wildcarding" means picking a domain or a
    /// subnet instead of one hostname or address, never a `*` pattern.
    public static func tokens(for request: AlertRequest) -> [AlertToken] {
        var out: [AlertToken] = []
        let incoming = request.direction == .incoming
        let phrase = portPhrase(request)
        let hasHost = request.bestName != nil || IPAddressSyntax.isValid(request.remoteAddress)
        func destination(_ label: String, _ scope: AlertScopeKind, advancedWithPort: Bool = false) {
            out.append(
                AlertToken(scope: scope, detail: .anyPortAndProtocol, title: incoming ? tr("Only from %@", label) : tr("Only %@", label), advanced: false))
            if let phrase {
                let title = incoming ? tr("Only from %@ and %@", label, phrase) : tr("Only %@ and %@", label, phrase)
                out.append(AlertToken(scope: scope, detail: .specificPortAndProtocol, title: title, advanced: advancedWithPort))
            }
        }
        if hasHost { destination(request.displayHost, .host) }
        if let name = request.bestName, let domain = registrableDomain(name), domain != name.lowercased() {
            destination(tr("domain %@", domain), .domain, advancedWithPort: true)
        }
        if request.bestName == nil, let net = subnet(of: request.remoteAddress) { destination(tr("subnet %@", net), .subnet, advancedWithPort: true) }
        if request.isLocalNetwork {
            out.append(
                AlertToken(
                    scope: .localNetwork, detail: .anyPortAndProtocol, title: incoming ? tr("Only from local network") : tr("Only local network"),
                    advanced: false))
        }
        if let phrase { out.append(AlertToken(scope: .port, detail: .specificPortAndProtocol, title: tr("Only %@", phrase), advanced: false)) }
        out.append(AlertToken(scope: .anyServer, detail: .anyPortAndProtocol, title: tr("Any connection"), advanced: false))
        return out
    }
    /// The default row, in Little Snitch's order: destination with port and protocol if the setting asks for specific ones, else
    /// the destination, else any connection. The destination is the full hostname when the default scope is Host, otherwise
    /// the registrable domain, with the other as the fallback.
    public static func defaultToken(for request: AlertRequest, choice: AlertChoice) -> AlertToken {
        let all = tokens(for: request)
        func find(_ scope: AlertScopeKind, _ detail: PortDetail) -> AlertToken? { all.first { $0.scope == scope && $0.detail == detail } }
        let specific = choice.portDetail != .anyPortAndProtocol
        switch choice.scope {
        case .anyServer: return find(.anyServer, .anyPortAndProtocol) ?? all[all.count - 1]
        case .port: if let t = find(.port, .specificPortAndProtocol) { return t }
        case .localNetwork: if let t = find(.localNetwork, .anyPortAndProtocol) { return t }
        default: break
        }
        let order: [AlertScopeKind] =
            choice.scope == .domain ? [.domain, .host, .subnet] : choice.scope == .subnet ? [.subnet, .host, .domain] : [.host, .domain, .subnet]
        for scope in order {
            if specific, let t = find(scope, .specificPortAndProtocol) { return t }
            if let t = find(scope, .anyPortAndProtocol) { return t }
        }
        return find(.anyServer, .anyPortAndProtocol) ?? all[all.count - 1]
    }

    public static func scopes(for request: AlertRequest) -> [AlertScopeKind] {
        var seen: [AlertScopeKind] = []
        for t in tokens(for: request) where !seen.contains(t.scope) { seen.append(t.scope) }
        return seen
    }

    // MARK: lifetimes

    /// The `PolicyCore` menu in Little Snitch's order (Forever | Until Quit, Until Logout, Until Restart | durations | Once),
    /// limited to what the connecting process can support. A service prompt supports all: the service fills the tokens.
    /// While rules are locked an answer counts once. A late one could only be a rule, and answering it says why it is not saved.
    public static func lifetimeGroups(for request: AlertRequest, editingLocked: Bool = false) -> [[LifetimeOption]] {
        if editingLocked && !request.isLate { return [[.once]] }
        return LifetimeOption.alertGroups.map { group in
            group.filter { option in
                switch option {
                case .once: !request.isLate
                // A program that gave up has often quit already, and such a rule would never count.
                case .untilQuit: !request.isLate && request.processEnded != true && (request.serviceFillsTokens || request.processInstanceID != nil)
                case .untilLogout: request.serviceFillsTokens || request.loginSessionID != nil
                case .untilRestart: request.serviceFillsTokens || request.bootID != nil
                default: true
                }
            }
        }.filter { !$0.isEmpty }
    }
    public static func lifetimes(for request: AlertRequest, editingLocked: Bool = false) -> [LifetimeOption] {
        lifetimeGroups(for: request, editingLocked: editingLocked).flatMap { $0 }
    }
    /// What an answer lasts when the wanted time is not on offer: this connection only, or two hours when nobody waits for it any more.
    static func fallbackLifetime(for request: AlertRequest) -> LifetimeOption { request.isLate ? .duration(7200) : .once }
    /// Why an item of the pop-up is greyed out, or nil when it can be chosen. Forever needs permission to edit rules and a
    /// process of the user's own; Until Quit needs a running process.
    public static func disabledReason(_ option: LifetimeOption, for request: AlertRequest, rulesEditable: Bool, sessionUserID: UInt32?) -> String? {
        switch option {
        case .forever:
            if !rulesEditable { return tr("Rule editing is turned off in Security settings.") }
            if let me = sessionUserID, request.userID != me, request.userID >= 500 || request.userID == 201 {
                return tr("This app belongs to another user.")
            }
            return nil
        case .untilQuit: return request.processEnded == true ? tr("The app has quit.") : nil
        default: return nil
        }
    }

    /// Domain suffix of a hostname from the Public Suffix List when the app can find it, else the last two labels.
    public static func registrableDomain(_ host: String) -> String? { RegistrableDomain.of(host) }
    public static func summary(for request: AlertRequest) -> String {
        let name = request.whoAsks
        let host = request.displayHost
        let port = request.remotePort.map(String.init)
        if request.direction == .incoming {
            return port.map { tr("%@ wants to accept an incoming connection from %@ on port %@", name, host, $0) }
                ?? tr("%@ wants to accept an incoming connection from %@", name, host)
        }
        return port.map { tr("%@ wants to connect to %@ on port %@", name, host, $0) } ?? tr("%@ wants to connect to %@", name, host)
    }

    // MARK: the rule

    /// Whether a lifetime keeps a rule (everything but Once).
    static func lifetime(_ option: LifetimeOption, for request: AlertRequest, now: Date) throws -> Lifetime? {
        // For service prompts the token stays nil: the service fills it from the prompted flow and refuses a different one.
        switch option {
        case .once, .forever: return nil
        case .untilQuit:
            guard request.serviceFillsTokens || request.processInstanceID != nil else {
                throw StoreError.invalid(tr("OpenConnection does not know which copy of the app is running, so “Until quit” cannot be used."))
            }
            return Lifetime(.untilProcessExit, token: request.serviceFillsTokens ? nil : request.processInstanceID)
        case .untilLogout:
            guard request.serviceFillsTokens || request.loginSessionID != nil else { throw StoreError.invalid(tr("The login session is unknown.")) }
            return Lifetime(.untilLogout, token: request.serviceFillsTokens ? nil : request.loginSessionID)
        case .untilRestart:
            guard request.serviceFillsTokens || request.bootID != nil else { throw StoreError.invalid(tr("The boot session is unknown.")) }
            return Lifetime(.untilRestart, token: request.serviceFillsTokens ? nil : request.bootID)
        case .duration(let seconds): return Lifetime(.untilDate, deadline: now.addingTimeInterval(seconds))
        }
    }

    /// How a rule recognises a program. A developer's team and code identifier follow it through moves and updates. Without a team
    /// anyone can sign a program with the same identifier, so the rule holds the path as well.
    private static func pattern(path: String, codeID: String?, team: String?, pathOnly: Bool) -> IdentityPattern {
        guard let codeID, !pathOnly else { return IdentityPattern(path: path) }
        guard let team else { return IdentityPattern(path: path, codeIdentifier: codeID) }
        KnownPrograms.shared.learn(identifier: codeID, team: team, path: path)
        return IdentityPattern(codeIdentifier: codeID, teamIdentifier: team, requireTrustedSignature: true)
    }

    /// Returns nil for Once: the verdict applies to this connection alone and nothing is stored.
    ///
    /// Defaults, as Little Snitch builds a rule from its alert: direction from the attempt; the scope sets endpoint, ports
    /// and protocol together (a port is stored only for TCP and UDP, the protocol whenever the rules can name it); the
    /// profile is the active one or none; `ownerUserID` is the connecting process's user when it is the signed-in user, so
    /// a standard user's rule is not a global one; `pathOnly` follows the "prefer path-based rules" setting; the helper is named
    /// when there is one, unless `everyHelper` asks for a rule about the whole app.
    public static func rule(
        for request: AlertRequest, action: Action, choice: AlertChoice, activeProfileID: String?, now: Date, priority: Int = 0, pathOnly: Bool = false,
        automatic: Bool = false, ownerUserID: UInt32? = nil, everyHelper: Bool = false
    ) throws -> Rule? {
        guard action == .allow || action == .deny else { throw StoreError.invalid(tr("Only Allow and Block can be saved as an answer.")) }
        if choice.lifetime == .once { return nil }
        var rule = Rule(id: UUID().uuidString, action: action, priority: priority)
        rule.process = pattern(path: request.processPath, codeID: request.processCodeID, team: request.processTeam, pathOnly: pathOnly)
        // The alert asks about "Terminal via curl", so the answer is not one for every other tool under Terminal.
        if !everyHelper, let helper = request.helperPath {
            rule.helper = pattern(path: helper, codeID: request.helperCodeID, team: request.helperTeam, pathOnly: pathOnly)
        }
        if let ownerUserID, request.userID == ownerUserID { rule.userID = ownerUserID }
        rule.direction = request.direction
        switch choice.scope {
        case .host: rule.destination = request.bestName.map { Destination(.host, $0) } ?? Destination(.ip, request.remoteAddress)
        case .domain:
            guard let domain = request.bestName.flatMap(registrableDomain) else {
                throw StoreError.invalid(tr("The name of this server is not known, so there is no domain to choose."))
            }
            rule.destination = Destination(.domain, domain)
        case .subnet:
            guard let net = subnet(of: request.remoteAddress) else { throw StoreError.invalid(tr("This connection has no address to build a subnet from.")) }
            rule.destination = Destination(.cidr, net)
        case .anyServer: break
        case .port: guard portPhrase(request) != nil else { throw StoreError.invalid(tr("This connection has no port or protocol to restrict to.")) }
        case .localNetwork: rule.destination = Destination(.localNetwork)
        }
        if choice.portDetail != .anyPortAndProtocol || choice.scope == .port {
            if request.transport == .tcp || request.transport == .udp, let port = request.remotePort { rule.ports = [PortRange(port)] }
            if request.transport != .other { rule.transport = request.transport }
        }
        rule.lifetime = try lifetime(choice.lifetime, for: request, now: now)
        if choice.onlyInActiveProfile { rule.profileID = activeProfileID }
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .short
        let extra = choice.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        rule.notes =
            tr("Created from a question on %@: %@ to %@.", df.string(from: now), request.processName, request.displayHost) + (extra.isEmpty ? "" : " " + extra)
            + (automatic ? " " + RuleRepository.alertTimeoutMarker : "")
        return rule
    }
    /// The answer to a question that a rule of one's own raised. That rule stays, and two rules about the same place are told apart by how they
    /// name the app. An answer that names it in other words would not win for certain, and the app would go on asking.
    static func named(_ answer: Rule, like asking: Rule) -> Rule {
        guard asking.action == .ask, answer.destination == asking.destination, let process = asking.process,
            process.path != nil || process.codeIdentifier != nil
        else { return answer }
        var answer = answer
        answer.process = process
        if answer.helper != nil, let helper = asking.helper { answer.helper = helper }
        return answer
    }
    /// Approval of a rule made in an alert: approved when the user clicked, except a Forever rule while "mark new rules as
    /// unapproved" is on; never approved when the alert answered itself.
    public static func approval(for choice: AlertChoice, automatic: Bool, markNewRulesUnapproved: Bool) -> Bool {
        if automatic { return false }
        return !(choice.lifetime == .forever && markNewRulesUnapproved)
    }
}
