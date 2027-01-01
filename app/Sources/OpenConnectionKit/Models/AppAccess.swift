import Foundation
import PolicyCore
import PolicyWire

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
public struct AppSubject: Equatable, Sendable {
    public var path: String
    /// Whose rules are this program's: what the filter found, else what the file says.
    public var codeIdentifier: String?
    public var teamIdentifier: String?
    public var isApple: Bool
    /// How the filter recognised it. nil: not seen since the service started.
    private(set) var seen: SeenProgram?
    /// The developer's signature that the file shows, whatever the filter made of it.
    private(set) var claim: IdentityPattern?
    public init(path: String, codeIdentifier: String? = nil, teamIdentifier: String? = nil, isApple: Bool = false) {
        self.path = path
        self.codeIdentifier = codeIdentifier
        self.teamIdentifier = teamIdentifier
        self.isApple = isApple
        claim = ProgramNames(path: path, codeIdentifier: codeIdentifier, teamIdentifier: teamIdentifier, isTrusted: true).signed
    }
    /// What the file on disk says. Anyone can write a team into a signature that Apple issued no certificate for.
    init(path: String, signature: CodeSignatureInfo?) {
        self.init(
            path: path, codeIdentifier: signature?.identifier, teamIdentifier: signature?.adHoc == true ? nil : signature?.teamIdentifier,
            isApple: signature?.appleSigned ?? false)
    }
    /// The same program as the filter recognised it. What the file claims beyond that counts no more: a rule by it is another program's.
    func recognised(as seen: SeenProgram?) -> AppSubject {
        guard let seen else { return self }
        var subject = self
        subject.seen = seen
        (subject.codeIdentifier, subject.teamIdentifier) = (seen.identity.codeIdentifier, seen.identity.teamIdentifier)
        return subject
    }
    /// The program at `path`, as the filter recognised it. `signature` is read only for one it has not seen.
    static func of(_ path: String, seen: SeenProgram?, signature: (String) -> CodeSignatureInfo?) -> AppSubject {
        AppSubject(path: path, signature: seen == nil ? signature(path) : nil).recognised(as: seen)
    }
    /// The process as the filter reports it, for asking the policy engine.
    var process: ProcessIdentity {
        seen?.identity
            ?? ProcessIdentity(
                path: path, codeIdentifier: codeIdentifier, teamIdentifier: teamIdentifier, signatureTrusted: teamIdentifier != nil || isApple ? true : nil)
    }
    /// The process as the filter reports it where it cannot check it, as after an update in place. nil where it always could, or never.
    var unchecked: ProcessIdentity? { seen?.varies == true && seen?.identity.codeIdentifier != nil ? ProcessIdentity(path: path) : nil }
    /// Whether the filter knows the program and never saw it in another way, so that `process` is all there is to ask about.
    var isSettled: Bool { seen.map { $0.varies != true } ?? false }
    /// Whether a rule names this program. A rule for any process names none.
    func isNamed(by pattern: IdentityPattern?) -> Bool {
        guard let pattern, pattern.path != nil || pattern.codeIdentifier != nil else { return false }
        if let p = pattern.path, !StablePathKey.isSameProgram(p, path) { return false }
        if let c = pattern.codeIdentifier, let mine = codeIdentifier, c != mine { return false }
        // With no path only the signature says which program it is, and a missing team is not the one the rule asks for.
        if pattern.path == nil, codeIdentifier == nil || pattern.teamIdentifier != nil && teamIdentifier == nil { return false }
        if let t = pattern.teamIdentifier, let mine = teamIdentifier, t != mine { return false }
        return true
    }
    /// Whether two rules' paths, or a rule's and a connection's, stand for one program, as the engine reads them. Either may be absent.
    static func isSame(_ path: String?, _ other: String?) -> Bool {
        guard let path, let other else { return path == other }
        return StablePathKey.isSameProgram(path, other)
    }
    /// The program by its developer's signature, wherever it stands: as the filter checked it, else as the file shows it. nil without a developer.
    var signed: IdentityPattern? { seen.flatMap { ProgramNames($0.identity).signed } ?? claim }
    func names(pathOnly: Bool) -> ProgramNames {
        var names = ProgramNames(path: path, codeIdentifier: nil, teamIdentifier: nil, isTrusted: false)
        if !pathOnly { names.signed = signed }
        return names
    }
    /// How an allow names this program: by its developer's signature, which nobody else can show and which survives an update and a move, and
    /// by path alone only without one, or where the filter was seen not to be able to check it. One that did not connect yet is asked about
    /// should the filter not confirm what its file shows.
    func pattern(pathOnly: Bool) -> IdentityPattern {
        let isUnchecked = seen.map { $0.varies == true || !$0.hasDeveloper } ?? false
        guard !pathOnly, !isUnchecked, let signed else { return IdentityPattern(path: path) }
        KnownPrograms.shared.learn(identifier: signed.codeIdentifier, team: signed.teamIdentifier, path: path)
        return signed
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
        let seconds = policy.rules.secondIDs
        let named = policy.rules.individual.filter {
            $0.process != nil && $0.presentation == nil && $0.enabled != false && ($0.userID == nil || $0.userID == getuid())
                && !($0.groupID.map(lists.contains) ?? false)
        }
        var result: [String: AppStanding] = [:]
        for subject in subjects {
            // 192.0.2.1 is reserved for documentation (RFC 5737), and `.invalid` never resolves (RFC 2606).
            func answer(to process: ProcessIdentity) -> Decision {
                engine.evaluate(
                    Flow(
                        id: "standing-" + subject.path, process: process, userID: getuid(), direction: .outgoing, transport: .tcp,
                        remoteAddress: "192.0.2.1", remotePort: 443, verifiedHostnames: ["a-new-place.invalid"], profileID: profileID, timestamp: now))
            }
            var decision = answer(to: subject.process)
            // "Blocked" has to hold for every connection, also for those whose signature the filter could not check.
            if decision.action == .deny, let unchecked = subject.unchecked { decision = answer(to: unchecked) }
            let own = named.filter { subject.isNamed(by: $0.process) }
            let decided = decision.ruleID.flatMap { id in own.first { $0.id == id } }
            var access = AppAccess(decision.action)
            if decision.noRuleMatched == true, allowApplePrograms, subject.isApple, !subject.process.isScriptingTool, access != .allow { access = .allow }
            let places = own.filter { !coversWholeApp($0) && $0.direction != .incoming && !seconds.contains($0.id) }
            result[subject.path] = AppStanding(access: access, ruleID: decided?.id, exceptions: places.count)
        }
        return result
    }
}

extension RuleRepository {
    func subject(of path: String, signature: (String) -> CodeSignatureInfo?) -> AppSubject {
        AppSubject.of(path, seen: seenPrograms[path], signature: signature)
    }
    /// How a rule that allows the program at `path` names it (`AppSubject.pattern`).
    func pattern(for path: String, signature: (String) -> CodeSignatureInfo?) -> IdentityPattern {
        subject(of: path, signature: signature).pattern(pathOnly: settings.alert.preferPathBasedRules)
    }
    /// The program as a choice about it has to take it. Where the filter could not check it, as after an update in place, its file is read after
    /// all. If that is what its developer signed, the filter will know the program by it from the next start on, so what is chosen has to hold
    /// both ways, and the rules by that signature are this program's too. A file that only carries somebody's signature gets no rule of theirs,
    /// whether it connected yet or not.
    func chosen(
        _ subject: AppSubject, signature: (String) -> CodeSignatureInfo? = { CodeSignatureInfo.known(path: $0) },
        isIntact: (String) -> Bool = CodeSignatureInfo.isIntact
    ) -> AppSubject {
        guard subject.seen?.hasDeveloper != true else { return subject }
        let read = subject.claim == nil ? AppSubject(path: subject.path, signature: signature(subject.path)) : subject
        guard let seen = subject.seen else {
            // Nothing can be wrong with a file that is gone.
            let isGenuine = read.claim == nil || !FileManager.default.fileExists(atPath: subject.path) || isIntact(subject.path)
            return isGenuine ? read : AppSubject(path: subject.path)
        }
        guard let claim = read.claim, isIntact(subject.path) else { return AppSubject(path: subject.path).recognised(as: seen) }
        let identity = ProcessIdentity(
            path: subject.path, codeIdentifier: claim.codeIdentifier, teamIdentifier: claim.teamIdentifier, signatureTrusted: true)
        return read.recognised(as: SeenProgram(identity: identity, varies: true))
    }
    /// Decides for a whole app: replaces the rules that decided for it before, and keeps the ones for single places. nil forgets the decision,
    /// so the general choice applies again. Blocking wins over the places allowed one by one, because "blocked" has to mean blocked.
    /// A block takes two rules where the program has a signature (`RulePair`).
    public func setAccess(
        _ access: AppAccess?, for subject: AppSubject, pathOnly: Bool, isIntact: (String) -> Bool = CodeSignatureInfo.isIntact
    ) throws {
        try guardEditing()
        let subject = chosen(subject, isIntact: isIntact)
        // What is switched off decides nothing now and can be switched on again, and another user's choice is not this person's to take back.
        let old = rules.filter {
            AppStanding.coversWholeApp($0) && $0.enabled != false && ($0.userID == nil || $0.userID == getuid()) && subject.isNamed(by: $0.process)
        }
        var new: [Rule] = []
        if let access {
            var rule = Rule(id: UUID().uuidString, action: access.action, priority: access == .block ? RulePriority.extraHigh : RulePriority.regular)
            rule.process = subject.pattern(pathOnly: pathOnly)
            // Blocking covers both directions. Allowing or asking covers only what the app itself starts.
            if access != .block { rule.direction = .outgoing }
            rule.notes = tr("Set on the Apps page.")
            new = access == .block ? subject.names(pathOnly: pathOnly).rules(from: rule) : [rule]
        }
        // The new rule first: if it cannot be saved, the old decision still stands.
        try add(new, approved: true)
        if !old.isEmpty { try delete(ruleIDs: old.map(\.id)) }
        if access == .block { try closePlaces(of: subject) }
    }
    /// "Allow" on a blocked connection lifts one place to the priority of the block, where the narrower rule wins. Blocked was chosen after it.
    func closePlaces(of subject: AppSubject, comingInToo: Bool = false) throws {
        for rule in TemporaryVerdictRanking.closed(Array(rules.individual), of: subject, comingInToo: comingInToo) { try update(rule) }
    }
}
