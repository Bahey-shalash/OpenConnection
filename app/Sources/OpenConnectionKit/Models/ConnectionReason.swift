import Foundation
import PolicyCore
import PolicyWire

/// Why a connection is allowed, blocked or asked about, in sentences. It speaks of the rules in force now, which may have changed since the
/// connection was made.
public struct ConnectionReason: Equatable, Sendable {
    /// The names the app has for what the service calls by ID.
    struct Names {
        var list: (String) -> String?
        var profile: (String) -> String?
        var rule: (String) -> Rule?
    }
    /// What made the decision, so that the person can be taken to it.
    public enum Decider: Equatable, Sendable {
        case rule(String)
        case list(group: String, entry: String, site: String?)
        case blockEverything, protectionOff, appleApps
        /// No rule decided: the choice for apps without one does, the profile's while one is on.
        case noRule(profile: String?)
    }
    public let access: AppAccess
    public let decidedBy: Decider?
    /// "Blocked by the list “Ads”."
    public let title: String
    public var details: [String]

    init(_ reply: ExplainReply, names: Names) {
        let source: ExplainedRule?
        let other: String?
        if let blocker = reply.lookup?.blockedBy {
            access = .block
            source = blocker
            let next = reply.lookup?.otherwiseBlockedBy.map { Self.sentence(.block, $0, names) }
            other = next ?? Self.sentence(reply.connection, names)
        } else {
            access = AppAccess(reply.connection.action)
            source = reply.connection.rule
            other = reply.connectionOtherwise.map { Self.sentence($0, names) }
        }
        decidedBy = Self.decider(source, cause: reply.lookup?.blockedBy == nil ? reply.connection.cause : nil, profile: reply.activeProfileID)
        title = reply.lookup?.blockedBy == nil ? Self.sentence(reply.connection, names) : Self.sentence(access, source, names)
        var details: [String] = []
        if let alias = reply.lookup?.blockedAlias { details.append(tr("This site points to %@.", alias)) }
        if let source, let entry = Self.entry(of: source) { details.append(entry) }
        // Two entries of one list would say the same sentence twice.
        if source != nil, let other, other != title { details.append(tr("Without that: %@", other)) }
        for item in reply.exceptions {
            let list = names.list(item.groupID) ?? item.groupName ?? item.groupID
            details.append(tr("The list “%@” leaves out %@ because you allowed it.", list, item.exception.name))
        }
        if let id = reply.activeProfileID { details.append(tr("Profile in use: %@", names.profile(id) ?? id)) }
        self.details = details
    }

    private static func decider(_ rule: ExplainedRule?, cause: ExplainedCause?, profile: String?) -> Decider? {
        switch cause {
        case .blockEverything: return .blockEverything
        case .protectionOff: return .protectionOff
        case .appleProgram: return .appleApps
        case .ownTraffic, .nameLookup: return nil
        case nil: break
        }
        guard let rule else { return .noRule(profile: profile) }
        if rule.isBlocklist, let group = rule.groupID { return .list(group: group, entry: rule.ruleID, site: rule.destination) }
        return .rule(rule.ruleID)
    }

    /// What happened to `connection` itself, when the rules now say something else: "This connection was blocked 5 minutes ago." Without
    /// it, "Allowed" beside a blocked connection reads as a mistake.
    func earlier(_ connection: MonitorConnection) -> String? {
        let when = connection.lastSeen.formatted(.relative(presentation: .named))
        return switch connection.outcome {
        case .denied where access != .block: tr("This connection was blocked %@.", when)
        case .allowed where access != .allow: tr("This connection was allowed %@.", when)
        default: nil
        }
    }

    private static func sentence(_ verdict: ExplainedVerdict, _ names: Names) -> String {
        switch verdict.cause {
        case .blockEverything: tr("Blocked, because “Block Everything” is on.")
        case .protectionOff: tr("Allowed, because protection is off.")
        case .ownTraffic: tr("Allowed, because it is OpenConnection's own connection.")
        case .nameLookup: tr("Allowed, because macOS looks up names for your apps with it.")
        case .appleProgram: tr("Allowed, because it is part of macOS.")
        case nil: sentence(AppAccess(verdict.action), verdict.rule, names)
        }
    }
    /// "Entry in the list: ads.example.com", for a rule of a blocklist.
    private static func entry(of rule: ExplainedRule) -> String? {
        guard rule.isBlocklist, let entry = rule.destination else { return nil }
        return tr("Entry in the list: %@", entry)
    }
    /// What decided, for a made-up connection: the words "Why?" has for a real one.
    static func sentences(_ action: Action, by rule: ExplainedRule, names: Names) -> [String] {
        [sentence(AppAccess(action), rule, names)] + [entry(of: rule)].compactMap(\.self)
    }
    private static func sentence(_ access: AppAccess, _ rule: ExplainedRule?, _ names: Names) -> String {
        guard let rule else {
            switch access {
            case .allow: return tr("Allowed, because no rule blocks it.")
            case .ask: return tr("Asks, because no rule decides about it.")
            case .block: return tr("Blocked, because no rule allows it.")
            }
        }
        if rule.isBlocklist, let id = rule.groupID { return tr("Blocked by the list “%@”.", names.list(id) ?? rule.groupName ?? id) }
        let text = names.rule(rule.ruleID).map(RuleSummary.describe) ?? rule.destination ?? rule.ruleID
        switch access {
        case .allow: return tr("Allowed by your rule: %@", text)
        case .ask: return tr("Asks because of your rule: %@", text)
        case .block: return tr("Blocked by your rule: %@", text)
        }
    }
}

extension ConnectionReason.Names {
    @MainActor init(_ repository: RuleRepository) {
        list = { repository.groupMetadata[$0].map(RuleRepository.shownName) }
        profile = { id in repository.profiles.first { $0.id == id }?.name }
        rule = { repository.rule($0) }
    }
}

extension ConfigurationMirror {
    /// Asks the service why a connection like this one is decided the way it is. It opens no connection and records nothing.
    public func reason(for c: MonitorConnection) async throws -> ConnectionReason {
        guard let backend else { throw StoreError.invalid(tr("Connect the background service first.")) }
        func subject(_ path: String) async -> AppSubject {
            AppSubject(path: path, signature: await CodeSignatureInfo.load(path: path)).recognised(as: repository.seenPrograms[path])
        }
        let program = await subject(c.processPath)
        var helper: AppSubject?
        if let via = c.via { helper = await subject(via) }
        let address = PolicyValidator.isValid(Destination(.ip, c.remoteAddress)) ? c.remoteAddress : nil
        var request = ExplainRequest(
            host: c.host.flatMap { HostnameNormalizer.aceName($0, trailingDot: .stripOne) }, address: address, port: c.remotePort,
            transport: c.transport.flatMap(Transport.init(rawValue:)) ?? .tcp, direction: c.direction == .incoming ? .incoming : nil,
            process: program.process, isAppleProgram: program.isApple, helper: helper?.process, isAppleHelper: helper?.isApple)
        var reply = try await backend.explain(request)
        var reason = ConnectionReason(reply, names: ConnectionReason.Names(repository))
        // Blocked is only what is blocked also where the filter could not check the signature.
        let vias: [ProcessIdentity?] = helper.map { [$0.process, $0.unchecked].compactMap { $0 } } ?? [nil]
        let ways = [program.process, program.unchecked].compactMap { $0 }.flatMap { process in vias.map { (process, $0) } }
        for (process, via) in ways.dropFirst() where reason.access == .block {
            (request.process, request.helper) = (process, via)
            reply = try await backend.explain(request)
            reason = ConnectionReason(reply, names: ConnectionReason.Names(repository))
        }
        if request.host != nil, reply.lookup?.blockedBy == nil, let note = reply.connection.rule.flatMap({ unheardName($0.ruleID) }) {
            reason.details.append(note)
        }
        return reason
    }
    /// What to add where a rule allows a site by name while nothing sees which names are looked up.
    func unheardName(_ ruleID: String) -> String? {
        guard status.filterVerification?.dnsProxyConnected == false, repository.rules.rule(ruleID)?.allowsByName == true else { return nil }
        return tr("The DNS proxy is not connected, so this rule does not apply to real connections now.")
    }
}

extension Rule {
    /// A site allowed by its name is only recognised from the lookup the DNS proxy saw: a program's own word for the name allows nothing.
    var allowsByName: Bool {
        action == .allow && enabled != false && presentation == nil && (destination?.kind == .host || destination?.kind == .domain)
    }
}
