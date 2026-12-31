import Foundation
import PolicyCore

/// What an app may do at a place it has never contacted: the one question the Apps page answers for every app.
public enum AppAccess: String, CaseIterable, Identifiable, Sendable {
    case allow, ask, block
    public var id: String { rawValue }
    public var action: Action {
        switch self {
        case .allow: .allow
        case .ask: .ask
        case .block: .deny
        }
    }
    init(_ action: Action) {
        switch action {
        case .allow: self = .allow
        case .ask: self = .ask
        case .deny: self = .block
        }
    }
    public var title: String {
        switch self {
        case .allow: tr("Allowed")
        case .ask: tr("Asks")
        case .block: tr("Blocked")
        }
    }
}

/// An app's access and where it comes from: a rule for the whole app, or the choice for every app without one.
public struct AppStanding: Equatable, Sendable {
    public var access: AppAccess
    /// The rule that decides for the whole app. nil: nothing was decided for this app, so the general choice applies.
    public var ruleID: String?
    /// How many rules treat single places of this app differently.
    public var exceptions: Int
    public var isDefault: Bool { ruleID == nil }
    /// Whether a place with this status is stopped because the app as a whole is blocked. The general choice for new apps is no such block:
    /// a rule for one place wins over it.
    func stopsWholeApp(_ place: DestinationStatus.Kind?) -> Bool { access == .block && !isDefault && place != .allowed }
}

/// A program as rules can name it: by path, and by its signature when it has one.
public struct AppSubject: Equatable, Hashable, Sendable {
    public var path: String
    public var codeIdentifier: String?
    public var teamIdentifier: String?
    public var isApple: Bool
    public init(path: String, codeIdentifier: String? = nil, teamIdentifier: String? = nil, isApple: Bool = false) {
        self.path = path
        self.codeIdentifier = codeIdentifier
        self.teamIdentifier = teamIdentifier
        self.isApple = isApple
    }
    init(path: String, signature: CodeSignatureInfo?) {
        self.init(
            path: path, codeIdentifier: signature?.identifier, teamIdentifier: signature?.teamIdentifier, isApple: signature?.appleSigned ?? false)
    }
    /// The process as the filter would report it, for asking the policy engine.
    var process: ProcessIdentity {
        ProcessIdentity(
            path: path, codeIdentifier: codeIdentifier, teamIdentifier: teamIdentifier, signatureTrusted: teamIdentifier != nil || isApple ? true : nil)
    }
    /// Whether a rule names this program. A rule for any process names none.
    func isNamed(by pattern: IdentityPattern?) -> Bool {
        guard let pattern, pattern.path != nil || pattern.codeIdentifier != nil else { return false }
        if let p = pattern.path, !StablePathKey.isSameProgram(p, path) { return false }
        if let c = pattern.codeIdentifier, let mine = codeIdentifier, c != mine { return false }
        if pattern.path == nil, codeIdentifier == nil { return false }
        if let t = pattern.teamIdentifier, let mine = teamIdentifier, t != mine { return false }
        return true
    }
    /// Whether two rules' paths, or a rule's and a connection's, stand for one program, as the engine reads them. Either may be absent.
    static func isSame(_ path: String?, _ other: String?) -> Bool {
        guard let path, let other else { return path == other }
        return StablePathKey.isSameProgram(path, other)
    }
    /// How a new rule names this program: by its developer's signature when there is one, which survives an update and a move, else by path.
    func pattern(pathOnly: Bool) -> IdentityPattern {
        guard !pathOnly, let codeIdentifier, let teamIdentifier else { return IdentityPattern(path: path) }
        return IdentityPattern(codeIdentifier: codeIdentifier, teamIdentifier: teamIdentifier, requireTrustedSignature: true)
    }
}

extension AppStanding {
    /// Whether a rule decides for every place of its program: no place, port, protocol, helper, group or profile narrows it. One that only
    /// notifies, plays a sound or hides from the Map decides nothing.
    static func coversWholeApp(_ r: Rule) -> Bool {
        r.presentation == nil && (r.destination == nil || r.destination?.kind == .any) && r.ports == nil && r.transport == nil
            && r.protocolNumber == nil && r.helper == nil && r.groupID == nil && r.profileID == nil && r.direction != .incoming
    }

    /// What the rules in force say about each program, by path. The policy engine answers for a place that cannot exist, so the answer follows
    /// the same precedence as live traffic. Safe off the main actor: it only reads the values passed in.
    nonisolated static func evaluate(
        _ subjects: [AppSubject], configuration: Configuration, profileID: String?, allowApplePrograms: Bool, at now: Date
    ) -> [String: AppStanding] {
        guard let policy = try? configuration.policy(forProfile: profileID), var engine = try? PolicyEngine(policy: policy) else { return [:] }
        let lists = Set((policy.groups ?? []).filter(\.isBlocklist).map(\.id))
        let named = policy.rules.individual.filter {
            $0.process != nil && $0.presentation == nil && $0.enabled != false && ($0.userID == nil || $0.userID == getuid())
                && !($0.groupID.map(lists.contains) ?? false)
        }
        var result: [String: AppStanding] = [:]
        for subject in subjects {
            // 192.0.2.1 is reserved for documentation (RFC 5737), and `.invalid` never resolves (RFC 2606).
            let flow = Flow(
                id: "standing-" + subject.path, process: subject.process, userID: getuid(), direction: .outgoing, transport: .tcp,
                remoteAddress: "192.0.2.1", remotePort: 443, verifiedHostnames: ["a-new-place.invalid"], profileID: profileID, timestamp: now)
            let decision = engine.evaluate(flow)
            let own = named.filter { subject.isNamed(by: $0.process) }
            let decided = decision.ruleID.flatMap { id in own.first { $0.id == id } }
            var access = AppAccess(decision.action)
            if decision.noRuleMatched == true, allowApplePrograms, subject.isApple, !subject.process.isScriptingTool, access != .allow { access = .allow }
            result[subject.path] = AppStanding(
                access: access, ruleID: decided?.id, exceptions: own.filter { !coversWholeApp($0) && $0.direction != .incoming }.count)
        }
        return result
    }
}

extension RuleRepository {
    /// Decides for a whole app: replaces the rules that decided for it before, and keeps the ones for single places. nil forgets the decision,
    /// so the general choice applies again. Blocking wins over the places allowed one by one, because "blocked" has to mean blocked.
    public func setAccess(_ access: AppAccess?, for subject: AppSubject, pathOnly: Bool) throws {
        try guardEditing()
        // What is switched off decides nothing now and can be switched on again, and another user's choice is not this person's to take back.
        let old = rules.filter {
            AppStanding.coversWholeApp($0) && $0.enabled != false && ($0.userID == nil || $0.userID == getuid()) && subject.isNamed(by: $0.process)
        }
        var new: Rule?
        if let access {
            var rule = Rule(id: UUID().uuidString, action: access.action, priority: access == .block ? RulePriority.extraHigh : RulePriority.regular)
            rule.process = subject.pattern(pathOnly: pathOnly)
            // Blocking covers both directions. Allowing or asking covers only what the app itself starts.
            if access != .block { rule.direction = .outgoing }
            rule.notes = tr("Set on the Apps page.")
            new = rule
        }
        // The new rule first: if it cannot be saved, the old decision still stands.
        if let new { _ = try add(new, approved: true) }
        if !old.isEmpty { try delete(ruleIDs: old.map(\.id)) }
        if access == .block { try closePlaces(of: subject) }
    }
    /// "Allow" on a blocked connection lifts one place to the priority of the block, where the narrower rule wins. Blocked was chosen after it.
    func closePlaces(of subject: AppSubject) throws {
        // The block is for every place of the app itself, for this person: what is narrower in any other way is not this choice's to change.
        let above = rules.individual.filter {
            $0.action == .allow && $0.presentation == nil && $0.enabled != false && $0.helper == nil && $0.groupID == nil && $0.profileID == nil
                && ($0.userID == nil || $0.userID == getuid()) && $0.direction != .incoming
                && ($0.priority ?? RulePriority.regular) >= RulePriority.extraHigh && subject.isNamed(by: $0.process)
        }
        for var rule in above {
            rule.priority = rule.lifetime == nil ? RulePriority.regular : RulePriority.high
            try update(rule)
        }
    }
}
