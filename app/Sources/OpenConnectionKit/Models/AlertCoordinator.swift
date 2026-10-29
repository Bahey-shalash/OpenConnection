import Clocks
import Foundation
import Observation
import PolicyCore
import AgentClient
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
        case .tcp, .udp: r.remotePort.map { "port \($0) \(r.transport.title)" } ?? r.transport.title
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

    /// Scope choices as the vendor builds them (five kinds): any connection, local network, only this port and protocol,
    /// only this destination, only this destination and port and protocol. "Wildcarding" means picking a domain or a
    /// subnet instead of one hostname or address, never a `*` pattern.
    public static func tokens(for request: AlertRequest) -> [AlertToken] {
        var out: [AlertToken] = []
        let from = request.direction == .incoming ? "Only from " : "Only "
        let phrase = portPhrase(request)
        let hasHost = request.bestName != nil || IPAddressText.isIP(request.remoteAddress)
        func destination(_ label: String, _ scope: AlertScopeKind, advancedWithPort: Bool = false) {
            out.append(AlertToken(scope: scope, detail: .anyPortAndProtocol, title: from + label, advanced: false))
            if let phrase {
                out.append(AlertToken(scope: scope, detail: .specificPortAndProtocol, title: "\(from)\(label) and \(phrase)", advanced: advancedWithPort))
            }
        }
        if hasHost { destination(request.displayHost, .host) }
        if let name = request.bestName, let domain = registrableDomain(name), domain != name.lowercased() {
            destination("domain \(domain)", .domain, advancedWithPort: true)
        }
        if request.bestName == nil, let net = subnet(of: request.remoteAddress) { destination("subnet \(net)", .subnet, advancedWithPort: true) }
        if request.isLocalNetwork {
            out.append(
                AlertToken(
                    scope: .localNetwork, detail: .anyPortAndProtocol, title: request.direction == .incoming ? "Only from local network" : "Only local network",
                    advanced: false))
        }
        if let phrase { out.append(AlertToken(scope: .port, detail: .specificPortAndProtocol, title: "Only \(phrase)", advanced: false)) }
        out.append(AlertToken(scope: .anyServer, detail: .anyPortAndProtocol, title: "Any connection", advanced: false))
        return out
    }
    /// The default row, in the vendor's order: destination with port and protocol if the setting asks for specific ones, else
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

    /// The clone package's menu in vendor order (Forever | Until Quit, Until Logout, Until Restart | durations | Once),
    /// limited to what the connecting process can support. A service prompt supports all: the service fills the tokens.
    public static func lifetimeGroups(for request: AlertRequest) -> [[LifetimeOption]] {
        LifetimeOption.alertGroups.map { group in
            group.filter { option in
                switch option {
                case .untilQuit: request.serviceFillsTokens || request.processInstanceID != nil
                case .untilLogout: request.serviceFillsTokens || request.loginSessionID != nil
                case .untilRestart: request.serviceFillsTokens || request.bootID != nil
                default: true
                }
            }
        }.filter { !$0.isEmpty }
    }
    public static func lifetimes(for request: AlertRequest) -> [LifetimeOption] { lifetimeGroups(for: request).flatMap { $0 } }
    /// Why an item of the pop-up is greyed out, or nil when it can be chosen. Forever needs permission to edit rules and a
    /// process of the user's own; Until Quit needs a running process.
    public static func disabledReason(_ option: LifetimeOption, for request: AlertRequest, rulesEditable: Bool, sessionUserID: UInt32?) -> String? {
        switch option {
        case .forever:
            if !rulesEditable { return tr("Rule editing is turned off in Security settings.") }
            if let me = sessionUserID, request.userID != me, request.userID >= 500 || request.userID == 201 {
                return tr("This program belongs to another user.")
            }
            return nil
        case .untilQuit: return request.processEnded == true ? tr("The process has ended.") : nil
        default: return nil
        }
    }

    /// Domain suffix of a hostname from the Public Suffix List when the app can find it, else the last two labels.
    public static func registrableDomain(_ host: String) -> String? { RegistrableDomain.of(host) }
    public static func summary(for request: AlertRequest) -> String {
        let verb = request.direction == .incoming ? "wants to accept an incoming connection from" : "wants to connect to"
        let port = request.remotePort.map { " on port \($0)" } ?? ""
        return "\(request.processName) \(verb) \(request.displayHost)\(port)"
    }
    public static func scopeText(_ scope: AlertScopeKind, for request: AlertRequest) -> String {
        switch scope {
        case .host: "Only \(request.displayHost)"
        case .domain: "Domain \(request.bestName.flatMap(registrableDomain) ?? request.displayHost)"
        case .subnet: "Subnet \(subnet(of: request.remoteAddress) ?? request.displayHost)"
        case .anyServer: "Any server"
        case .port: "Only port \(request.remotePort.map(String.init) ?? "?")"
        case .localNetwork: "Only the local network"
        }
    }

    // MARK: the rule

    /// Whether a lifetime keeps a rule (everything but Once).
    static func lifetime(_ option: LifetimeOption, for request: AlertRequest, now: Date) throws -> Lifetime? {
        // For service prompts the token stays nil: the service fills it from the prompted flow and refuses a different one.
        switch option {
        case .once, .forever: return nil
        case .untilQuit:
            guard request.serviceFillsTokens || request.processInstanceID != nil else {
                throw StoreError.invalid("The process instance is unknown, so Until quit cannot be used.")
            }
            return Lifetime(.untilProcessExit, token: request.serviceFillsTokens ? nil : request.processInstanceID)
        case .untilLogout:
            guard request.serviceFillsTokens || request.loginSessionID != nil else { throw StoreError.invalid("The login session is unknown.") }
            return Lifetime(.untilLogout, token: request.serviceFillsTokens ? nil : request.loginSessionID)
        case .untilRestart:
            guard request.serviceFillsTokens || request.bootID != nil else { throw StoreError.invalid("The boot session is unknown.") }
            return Lifetime(.untilRestart, token: request.serviceFillsTokens ? nil : request.bootID)
        case .duration(let seconds): return Lifetime(.untilDate, deadline: now.addingTimeInterval(seconds))
        }
    }

    /// Returns nil for Once: the verdict applies to this connection alone and nothing is stored.
    ///
    /// Defaults follow the recovered alert-to-rule findings: direction from the attempt; the scope sets endpoint, ports
    /// and protocol together (a port is stored only for TCP and UDP, the protocol whenever the rules can name it); the
    /// profile is the active one or none; `ownerUserID` is the connecting process's user when it is the signed-in user, so
    /// a standard user's rule is not a global one; `pathOnly` follows the "prefer path-based rules" setting.
    public static func rule(
        for request: AlertRequest, action: Action, choice: AlertChoice, activeProfileID: String?, now: Date, priority: Int = 0, pathOnly: Bool = false,
        automatic: Bool = false, ownerUserID: UInt32? = nil
    ) throws -> Rule? {
        guard action == .allow || action == .deny else { throw StoreError.invalid("Only Allow and Deny can be saved from an alert.") }
        if choice.lifetime == .once { return nil }
        var rule = Rule(id: UUID().uuidString, action: action, priority: priority)
        if let code = request.processCodeID, !pathOnly {
            rule.process = IdentityPattern(
                codeIdentifier: code, teamIdentifier: request.processTeam, requireTrustedSignature: request.processTeam == nil ? nil : true)
        } else {
            rule.process = IdentityPattern(path: request.processPath)
        }
        if let ownerUserID, request.userID == ownerUserID { rule.userID = ownerUserID }
        rule.direction = request.direction
        switch choice.scope {
        case .host: rule.destination = request.bestName.map { Destination(.host, $0) } ?? Destination(.ip, request.remoteAddress)
        case .domain:
            guard let domain = request.bestName.flatMap(registrableDomain) else {
                throw StoreError.invalid("This connection has no verified hostname to build a domain from.")
            }
            rule.destination = Destination(.domain, domain)
        case .subnet:
            guard let net = subnet(of: request.remoteAddress) else { throw StoreError.invalid("This connection has no address to build a subnet from.") }
            rule.destination = Destination(.cidr, net)
        case .anyServer: break
        case .port: guard portPhrase(request) != nil else { throw StoreError.invalid("This connection has no port or protocol to restrict to.") }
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
            "Created from a connection alert on \(df.string(from: now)): \(request.processName) to \(request.displayHost)." + (extra.isEmpty ? "" : " " + extra)
            + (automatic ? " " + RuleStore.alertTimeoutMarker : "")
        return rule
    }
    /// Approval of a rule made in an alert: approved when the user clicked, except a Forever rule while "mark new rules as
    /// unapproved" is on; never approved when the alert answered itself.
    public static func approval(for choice: AlertChoice, automatic: Bool, markNewRulesUnapproved: Bool) -> Bool {
        if automatic { return false }
        return !(choice.lifetime == .forever && markNewRulesUnapproved)
    }
}

enum IPAddressText {
    static func isIP(_ s: String) -> Bool {
        var a = in_addr()
        var b = in6_addr()
        return inet_pton(AF_INET, s, &a) == 1 || inet_pton(AF_INET6, s, &b) == 1
    }
}

/// Alerts that are not about a single connection (configuration problems, service errors, and similar).
public struct GeneralAlert: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var title: String
    public var message: String
    public init(id: UUID = UUID(), title: String, message: String) {
        self.id = id
        self.title = title
        self.message = message
    }
}
/// Which alert the window shows next. Connection alerts always come first, then general alerts, then the new-network question.
public enum AlertKind: Equatable, Sendable { case connection, general, newNetwork }

@MainActor @Observable public final class AlertCoordinator {
    public private(set) var pending: [AlertRequest] = []
    public private(set) var generalAlerts: [GeneralAlert] = []
    public private(set) var status = "No service connected."
    public private(set) var busy = false
    public private(set) var remainingSeconds: Int?
    public private(set) var totalSeconds: Int?
    public var choice = AlertChoice()
    public var source: (any PromptSource)?
    public var authoring: (any RuleAuthoring)?
    public var settings: () -> AppSettings.Alert = { AppSettings.Alert() }
    public var activeProfileID: () -> String? = { nil }
    /// The signed-in user. A rule for that user's own process is stored as theirs, not as a global rule.
    public var sessionUserID: () -> UInt32? = { nil }
    /// Whether a Forever rule made here starts out unapproved (Settings > Advanced).
    public var markNewRulesUnapproved: () -> Bool = { false }
    public var clock: any WallClock
    public var notifier: (any UserNotifying)?
    public var notificationsEnabled: (NotificationKind) -> Bool = { _ in true }
    /// True while this app is frontmost. Pending-alert notifications are only posted when it is not.
    public var appIsActive: () -> Bool = { false }
    /// Supplied by the profile controller: whether an unknown network is waiting for a decision.
    public var newNetworkPending: () -> Bool = { false }
    public private(set) var autoDecisions: [(request: AlertRequest, action: Action)] = []
    public var onAnswered: ((AlertRequest, Action, Rule?) -> Void)?
    /// Alert shrunk to a corner badge. Cleared when a new alert arrives unless `keepMinimized` is on.
    public private(set) var isMinimized = false
    public var keepMinimized = false
    public private(set) var shownAt: Date?
    public private(set) var terminated: Set<String> = []
    public private(set) var identityCheckDisabled: Set<UUID> = []
    private var lastCurrent: UUID?

    public init(clock: any WallClock = SystemClock()) { self.clock = clock }
    public var current: AlertRequest? { pending.first }
    public var queuedBehind: Int { max(0, pending.count - 1) }
    public var currentGeneral: GeneralAlert? { generalAlerts.first }
    /// What the alert window should show now, by priority.
    public var nextKind: AlertKind? {
        if current != nil { return .connection }
        if currentGeneral != nil { return .general }
        if newNetworkPending() { return .newNetwork }
        return nil
    }

    // MARK: queue

    /// Fetches prompts from the source and merges them. Local-only requests stay pending.
    public func refresh() async {
        guard let source else { return }
        do {
            let fetched = try await source.fetchRequests()
            let known = Set(pending.map(\.id))
            let ids = Set(fetched.map(\.id))
            let added = fetched.filter { !known.contains($0.id) }
            pending = pending.filter { ids.contains($0.id) } + added
            status = "\(pending.count) pending"
            for r in added { announce(r) }
            syncCurrent()
        } catch { status = "Could not read prompts: \(error)" }
    }
    public func enqueue(_ request: AlertRequest) {
        guard !pending.contains(where: { $0.id == request.id }) else { return }
        pending.append(request)
        announce(request)
        syncCurrent()
    }
    private func announce(_ r: AlertRequest) {
        guard !appIsActive(), notificationsEnabled(.connectionAlert) else { return }
        notifier?.post(kind: .connectionAlert, title: "Connection alert", body: "\(r.processName) → \(r.displayHost)")
    }
    public func postGeneral(_ alert: GeneralAlert) { generalAlerts.append(alert) }
    public func dismissGeneral(_ id: UUID) { generalAlerts.removeAll { $0.id == id } }

    private func syncCurrent() {
        guard lastCurrent != current?.id else { return }
        lastCurrent = current?.id
        automaticFailures = 0
        guard let current else {
            remainingSeconds = nil
            totalSeconds = nil
            shownAt = nil
            if !keepMinimized { isMinimized = false }
            return
        }
        if !keepMinimized { isMinimized = false }
        shownAt = clock.now()
        let s = settings()
        var next = AlertChoice(defaults: s)
        let lifetimes = AlertRuleBuilder.lifetimes(for: current)
        let token = AlertRuleBuilder.defaultToken(for: current, choice: next)
        next.scope = token.scope
        next.portDetail = token.detail
        if !lifetimes.contains(next.lifetime) { next.lifetime = .once }
        choice = next
        if s.timeoutEnabled || current.signatureIssue != nil {
            // An identity problem is always answered by the timer with a denial, whatever the setting says.
            totalSeconds = max(1, s.timeoutSeconds)
            remainingSeconds = totalSeconds
        } else {
            remainingSeconds = nil
            totalSeconds = nil
        }
    }
    public func select(_ token: AlertToken) {
        choice.scope = token.scope
        choice.portDetail = token.detail
    }
    public var selectedTokenID: String { "\(choice.scope.rawValue)/\(choice.portDetail.rawValue)" }

    // MARK: minimize

    public func minimize() {
        guard current != nil else { return }
        isMinimized = true
    }
    public func restore() { isMinimized = false }

    // MARK: answering

    /// Keyboard confirmation is ignored for the first second so a key pressed for something else cannot answer an alert.
    public func keyboardConfirm(_ action: Action) async {
        guard let shownAt, clock.now().timeIntervalSince(shownAt) >= 1 else { return }
        await submit(action)
    }

    public func submit(_ action: Action) async {
        await submit(action, priority: 0)
    }
    private var automaticAnswer = false
    /// Failed automatic answers in a row for the current alert. From the second one the answer is sent without a rule.
    private var automaticFailures = 0
    private func submit(_ action: Action, priority: Int) async {
        guard let request = current, !busy, action == .allow || action == .deny else { return }
        busy = true
        defer { busy = false }
        var rule: Rule?
        let pathOnly = identityCheckDisabled.contains(request.id) || settings().preferPathBasedRules
        do {
            if !(automaticAnswer && automaticFailures > 0) {
                rule = try AlertRuleBuilder.rule(
                    for: request, action: action, choice: choice, activeProfileID: activeProfileID(), now: clock.now(), priority: priority, pathOnly: pathOnly,
                    automatic: automaticAnswer, ownerUserID: sessionUserID())
            }
        } catch {
            status = "\(error). Choose a different scope or lifetime."
            return
        }
        let serviceStores = await source?.storesRules(for: request) ?? false
        var outcome = PromptOutcome()
        do {
            if let source {
                outcome = try await source.respond(
                    to: request, action: action, rule: serviceStores ? rule : nil, rememberIdentity: serviceStores && rule != nil ? true : nil)
            }
        } catch {
            if case AgentClientError.service(.stalePrompt) = error {
                pending.removeAll { $0.id == request.id }
                lastCurrent = nil
                syncCurrent()
                status = "That connection was already answered or has expired."
                return
            }
            status = Self.describe(error, serviceStores: serviceStores && rule != nil)
            return
        }
        pending.removeAll { $0.id == request.id }
        var message = "\(action == .allow ? "Allowed" : "Denied") \(request.processName) to \(request.displayHost)."
        if let rule {
            if serviceStores {
                message +=
                    outcome.ruleStored
                    ? " Rule saved by the service." : " The service answered but did not store the rule: \(outcome.ruleError ?? "unknown reason")."
                if outcome.ruleStored, let id = outcome.ruleID,
                    !AlertRuleBuilder.approval(for: choice, automatic: automaticAnswer, markNewRulesUnapproved: markNewRulesUnapproved())
                {
                    authoring?.markUnapprovedWhenSeen(id)
                }
                if outcome.ruleStored, let kept = outcome.codeRequirementsStored, !kept.isEmpty { message += " The program's signature was remembered." }
            } else {
                let approved = AlertRuleBuilder.approval(for: choice, automatic: automaticAnswer, markNewRulesUnapproved: markNewRulesUnapproved())
                do {
                    _ = try authoring?.add(rule, approved: approved)
                    message += approved ? " Rule saved." : " Rule saved for your review under Unapproved."
                } catch { message += " The verdict was sent, but the rule was not saved: \(error)" }
            }
        }
        status = message
        lastCurrent = nil
        syncCurrent()
        onAnswered?(request, action, rule)
    }
    /// A readable message for a failed answer. A rejected rule leaves the prompt pending, so say so.
    static func describe(_ error: any Error, serviceStores: Bool) -> String {
        if case AgentClientError.service(let reply) = error {
            switch reply {
            case .invalid(let why):
                return
                    "The service rejected the \(serviceStores ? "rule" : "answer"): \(why). The connection is still waiting. Change the scope or "
                    + "lifetime, or answer with Once."
            case .unauthorized: return "The service refused this change: this user may not write rules. The connection is still waiting."
            case .storageFailure: return "The service could not save the answer. The connection is still waiting."
            case .stopped, .unavailable: return "The service is not available. The connection is still waiting."
            default: return "The service did not confirm the answer (\(reply.wire)). Refresh before answering again."
            }
        }
        return "The service did not confirm the answer. Refresh before answering again: \(error)"
    }

    /// Closes the alert locally without an answer. The service applies its own expiry.
    public func dismissCurrent() {
        guard let request = current else { return }
        pending.removeAll { $0.id == request.id }
        status = "Dismissed \(request.processName) without an answer. The service decides when it expires."
        lastCurrent = nil
        syncCurrent()
    }

    // MARK: terminated processes

    private func key(_ r: AlertRequest) -> String { r.processInstanceID ?? r.processPath }
    /// Called when the OS reports that a process exited (instance identifier when known, else its path).
    public func processDidTerminate(_ identifier: String) { terminated.insert(identifier) }
    /// True when the service says the process ended, or the app was told so locally.
    public func isTerminated(_ r: AlertRequest) -> Bool { r.processEnded == true || (r.processEnded == nil && terminated.contains(key(r))) }
    public var hasEnded: Bool { pending.contains { isTerminated($0) } }
    /// Other pending attempts from the same (terminated) process.
    public func siblings(of r: AlertRequest) -> [AlertRequest] { pending.filter { $0.id != r.id && key($0) == key(r) } }
    /// Cancels the current attempt. With `all`, every other pending attempt of that process goes too. The service has no cancel
    /// call yet, so the attempts are dropped here and the service's own expiry denies them.
    public func cancelCurrent(all: Bool = false) {
        guard let request = current else { return }
        let others = all ? siblings(of: request).map(\.id) : []
        let drop = Set([request.id] + others)
        pending.removeAll { drop.contains($0.id) }
        status = drop.count > 1 ? "Cancelled \(drop.count) connection attempts by \(request.processName)." : "Cancelled the attempt by \(request.processName)."
        lastCurrent = nil
        syncCurrent()
    }

    /// Cancels through the service when it offers that (it checks itself that the process ended), else locally.
    public func cancel(all: Bool) async {
        guard let request = current else { return }
        guard let source, await source.cancelsViaService(request) else {
            cancelCurrent(all: all)
            return
        }
        do {
            let tokens = Set(try await source.cancel(request, includeOthers: all))
            let name = request.processName
            pending.removeAll { tokens.contains($0.id) }
            status = tokens.count > 1 ? "Cancelled \(tokens.count) connection attempts by \(name)." : "Cancelled the attempt by \(name)."
            lastCurrent = nil
            syncCurrent()
        } catch { status = Self.describeCancel(error) }
    }
    /// Cancels every attempt whose process has ended.
    public func cancelAllEnded() async {
        if let source, let request = current, await source.cancelsViaService(request) {
            do {
                let tokens = Set(try await source.cancelAllEnded())
                pending.removeAll { tokens.contains($0.id) }
                status = "Cancelled \(tokens.count) attempt(s) of ended processes."
                lastCurrent = nil
                syncCurrent()
            } catch { status = Self.describeCancel(error) }
        } else {
            let ended = pending.filter { isTerminated($0) }.map(\.id)
            pending.removeAll { ended.contains($0.id) }
            status = "Cancelled \(ended.count) attempt(s) of ended processes."
            lastCurrent = nil
            syncCurrent()
        }
    }
    static func describeCancel(_ error: any Error) -> String {
        if case AgentClientError.service(let reply) = error {
            switch reply {
            case _ where reply.failure == .processRunning:
                return "The service says this process is still running, so its attempt cannot be cancelled."
            case .unauthorized: return "The service refused to cancel this attempt."
            default: return "The service did not cancel the attempt (\(reply.wire))."
            }
        }
        return "Could not cancel: \(error)"
    }

    // MARK: identity problems (service)

    /// True when the service decides the code-signature panel of this prompt (it sent the old and the new identity).
    public func identityViaService(_ r: AlertRequest) -> Bool { r.identityChange != nil }
    /// Accept Modification, Deny Any Connection or Disable Identity Check, answered by the service. A finished flow leaves the
    /// queue. When the normal policy still asks, the same prompt comes back without the identity change and shows its usual buttons.
    public func resolveIdentity(_ action: IdentityChangeAction) async {
        guard let request = current, let source, !busy, request.identityChange != nil else { return }
        busy = true
        defer { busy = false }
        do {
            let r = try await source.resolveIdentityChange(request, action: action)
            if let ruleError = r.ruleError { status = "The flow was denied, but the deny rule was not stored: \(ruleError)." }
            if r.answered {
                pending.removeAll { $0.id == request.id }
                let verdict = r.answeredAs.map { $0 == .allow ? "Allowed" : $0 == .deny ? "Denied" : "Answered" } ?? "Answered"
                status =
                    "\(verdict) \(request.processName). "
                    + (action == .denyAnyConnection
                        ? "A deny rule for every connection of this program was made."
                        : action == .acceptModification ? "The new signature was accepted." : "Its identity is no longer checked.")
                lastCurrent = nil
                syncCurrent()
                onAnswered?(request, r.answeredAs ?? .deny, nil)
            } else if let next = r.next, let i = pending.firstIndex(where: { $0.id == request.id }) {
                pending[i] = next
                lastCurrent = nil
                syncCurrent()
                status =
                    action == .acceptModification
                    ? "The new signature was accepted. The connection still needs your answer."
                    : "Identity checking is off for \(request.processName). The connection still needs your answer."
            }
        } catch { status = Self.describeIdentity(error) }
    }
    static func describeIdentity(_ error: any Error) -> String {
        if case AgentClientError.service(let reply) = error {
            if reply.failure == .identityChangePending {
                return tr("This connection is waiting for a decision about the changed program. Use the signature panel first.")
            }
            return ServiceText.describe(reply)
        }
        return "The service did not answer: \(error)"
    }

    // MARK: identity problems (local fallback)

    /// Extra-high priority deny rule for every connection of this process, then the verdict.
    public func denyAnyConnection() async {
        guard current != nil else { return }
        choice.scope = .anyServer
        choice.portDetail = .anyPortAndProtocol
        choice.lifetime = .forever
        await submit(.deny, priority: 2)
    }
    /// Stops validating this process: rules made in this alert match by path only.
    public func disableIdentityCheck() {
        guard let request = current else { return }
        identityCheckDisabled.insert(request.id)
        status = "Identity checks are off for \(request.processName) in this alert. The rule matches by path only."
    }
    public func identityPanelVisible(_ r: AlertRequest) -> Bool { r.signatureIssue != nil && !identityCheckDisabled.contains(r.id) }

    // MARK: countdown

    /// Advances the countdown by one second. Call once per second from a timer.
    public func tick() async {
        guard let remaining = remainingSeconds, let request = current else { return }
        if remaining > 1 {
            remainingSeconds = remaining - 1
            return
        }
        remainingSeconds = nil
        let action: TimeoutAction = request.signatureIssue != nil ? .deny : settings().timeoutAction
        // The automatic answer saves an Until Quit rule when it can, as the timer's own origin.
        var automatic = AlertChoice(defaults: settings())
        let token = AlertRuleBuilder.defaultToken(for: request, choice: automatic)
        automatic.scope = token.scope
        automatic.portDetail = token.detail
        automatic.lifetime = AlertRuleBuilder.lifetimes(for: request).contains(.untilQuit) ? .untilQuit : .once
        choice = automatic
        switch action {
        case .allow, .deny:
            let verdict: Action = action == .allow ? .allow : .deny
            automaticAnswer = true
            await submit(verdict)
            automaticAnswer = false
            if current?.id == request.id {
                // The answer did not go through (busy, no rule, rejected or no connection): keep the deadline and try again at the
                // next tick. `submit` has put the reason in `status`.
                automaticFailures += 1
                remainingSeconds = 1
            } else if !pending.contains(where: { $0.id == request.id }) {
                autoDecisions.append((request, verdict))
                if notificationsEnabled(.alertTimeout) {
                    notifier?.post(
                        kind: .alertTimeout, title: verdict == .allow ? "Connection allowed automatically" : "Connection denied automatically",
                        body: "\(request.processName) → \(request.displayHost)")
                }
            }
        case .cancel: dismissCurrent()
        }
    }
    public func cancelAutomaticConfirmation() { remainingSeconds = nil }
}
