import Foundation
import PolicyCore

/// How a process or helper (via) is identified in a rule editor.
public enum IdentificationMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case any, path, codeID, teamAndCodeID, trustedSignature
    public var id: String { rawValue }
    var title: String {
        switch self {
        case .any: tr("Any app")
        case .path: tr("Its location")
        case .codeID: tr("Its identifier")
        case .teamAndCodeID: tr("Its developer and identifier")
        case .trustedSignature: tr("Any app with a trusted signature")
        }
    }
    /// What the editor calls it for the helper: a rule that names none holds for connections made without one too.
    var helperTitle: String { self == .any ? tr("With or without") : title }
}

public enum PriorityLevel: Int, CaseIterable, Identifiable, Sendable {
    case normal = 0, high = 1, extraHigh = 2
    public var id: Int { rawValue }
    var title: String {
        switch self {
        case .normal: tr("Normal")
        case .high: tr("High")
        case .extraHigh: tr("Extra high")
        }
    }
}

public struct ValidationIssue: Equatable, Identifiable, Sendable {
    public enum Severity: Sendable { case error, warning }
    public let field: String
    public let message: String
    public let severity: Severity
    public var id: String { field + message }
}

/// Editable form model covering every `PolicyCore.Rule` field. `makeRule()` is the only way to turn it into a Rule.
public struct RuleDraft: Codable, Equatable, Sendable {
    public struct IdentityDraft: Codable, Equatable, Sendable {
        public var mode: IdentificationMode = .any
        public var path = ""
        public var codeIdentifier = ""
        public var teamIdentifier = ""
        /// The pattern the draft was made from. It can hold more than the editor shows, such as the path next to a code identifier.
        private var original: IdentityPattern?
        public init() {}
        init(_ pattern: IdentityPattern?) {
            guard let pattern else { return }
            original = pattern
            path = pattern.path ?? ""
            codeIdentifier = pattern.codeIdentifier ?? ""
            teamIdentifier = pattern.teamIdentifier ?? ""
            if pattern.requireTrustedSignature == true && pattern.path == nil && pattern.codeIdentifier == nil && pattern.teamIdentifier == nil {
                mode = .trustedSignature
            } else if pattern.teamIdentifier != nil {
                mode = .teamAndCodeID
            } else if pattern.codeIdentifier != nil {
                mode = .codeID
            } else if pattern.path != nil {
                mode = .path
            }
        }
        func pattern() -> IdentityPattern? {
            func trimmed(_ s: String) -> String? {
                let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                return t.isEmpty ? nil : t
            }
            // Dropping a part the editor does not show would make the rule match more programs, so an untouched identity stays whole.
            if let original, self == Self(original) { return original }
            switch mode {
            case .any: return nil
            case .path: return IdentityPattern(path: trimmed(path).map(RuleDraft.programPath))
            case .codeID: return IdentityPattern(codeIdentifier: trimmed(codeIdentifier))
            case .teamAndCodeID:
                return IdentityPattern(codeIdentifier: trimmed(codeIdentifier), teamIdentifier: trimmed(teamIdentifier), requireTrustedSignature: true)
            case .trustedSignature: return IdentityPattern(requireTrustedSignature: true)
            }
        }
        func issues(_ label: String) -> [ValidationIssue] {
            func empty(_ s: String) -> Bool { s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            switch mode {
            case .any, .trustedSignature: return []
            case .path:
                if empty(path) { return [.init(field: label, message: tr("Enter an executable path."), severity: .error)] }
                if !path.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("/") {
                    return [.init(field: label, message: tr("A path must be absolute."), severity: .error)]
                }
            case .codeID:
                if empty(codeIdentifier) { return [.init(field: label, message: tr("Enter a code identifier."), severity: .error)] }
            case .teamAndCodeID:
                if empty(codeIdentifier) || empty(teamIdentifier) {
                    return [.init(field: label, message: tr("Enter both a developer team and a code identifier."), severity: .error)]
                }
            }
            return []
        }
    }

    public var id: String
    public var action: Action = .allow
    public var enabled = true
    public var priority: Int = 0
    public var groupID: String? = nil
    public var profileID: String? = nil
    public var process = IdentityDraft()
    public var via = IdentityDraft()
    public var restrictToUser = false
    /// Whom the rule is for while `restrictToUser` is on: at first the user who makes it.
    public var userID: UInt32
    public var direction: Direction? = .outgoing
    public var transport: Transport? = nil
    public var customProtocolNumber: String = ""
    public var notes = ""
    public var requiresLocalIdentityBaseline = false
    public var ports = ""
    public var destinationKind: DestinationKind = .any
    public var destinationText = ""
    public var lifetimeKind: LifetimeKind = .forever
    public var deadline: Date
    public var lifetimeToken = ""
    public var hideFromMonitor = false
    public var notify = false
    public var playSound = false
    private var unshown = Unshown()

    /// What a rule says that the editor has no field for. An edit keeps it: a rule that only shows a notification would otherwise start to
    /// allow connections.
    private struct Unshown: Codable, Equatable, Sendable {
        var presentation: PresentationKind?
        var notificationCondition: NotificationCondition?
        var bpfTarget: Bool?
        var isApproved: Bool?
    }

    /// `now` is the time of the editor: a new rule with an expiry date starts an hour from it.
    public init(id: String = UUID().uuidString, now: Date, userID: UInt32 = getuid()) {
        self.id = id
        self.userID = userID
        deadline = now.addingTimeInterval(3600)
    }

    public init(rule: Rule, now: Date, userID: UInt32 = getuid()) {
        id = rule.id
        self.userID = userID
        deadline = now.addingTimeInterval(3600)
        action = rule.action
        enabled = rule.enabled != false
        priority = rule.priority ?? 0
        groupID = rule.groupID
        profileID = rule.profileID
        process = IdentityDraft(rule.process)
        via = IdentityDraft(rule.helper)
        if let user = rule.userID {
            restrictToUser = true
            self.userID = user
        }
        direction = rule.direction
        transport = rule.transport
        customProtocolNumber = rule.protocolNumber.map(String.init) ?? ""
        notes = rule.shownNotes ?? ""
        requiresLocalIdentityBaseline = rule.requiresLocalIdentityBaseline == true
        ports = Self.formatPorts(rule.ports)
        if let destination = rule.destination {
            destinationKind = destination.kind
            destinationText = (destination.values ?? destination.value.map { [$0] } ?? []).joined(separator: ", ")
        }
        if let lifetime = rule.lifetime {
            lifetimeKind = lifetime.kind
            deadline = lifetime.deadline ?? deadline
            lifetimeToken = lifetime.token ?? ""
        }
        hideFromMonitor = rule.hideFromMonitor == true
        notify = rule.notify == true
        playSound = rule.playSound == true
        unshown = Unshown(
            presentation: rule.presentation, notificationCondition: rule.notificationCondition, bpfTarget: rule.bpfTarget, isApproved: rule.isApproved)
    }

    /// What the rule does instead of deciding: notify, play a sound or leave connections out of the Map. Nil for a rule that decides.
    var presentation: PresentationKind? { unshown.presentation }
    /// The decision the editor shows: none for a rule that only presents. Choosing one makes it a rule that decides and still presents.
    public var decision: Action? {
        get { unshown.presentation == nil ? action : nil }
        set {
            guard let newValue else { return }
            switch unshown.presentation {
            case .notify: notify = true
            case .playSound: playSound = true
            case .hideFromMonitor: hideFromMonitor = true
            case nil: break
            }
            (unshown.presentation, unshown.notificationCondition) = (nil, nil)
            action = newValue
        }
    }
    public var priorityLevel: PriorityLevel {
        get { PriorityLevel(rawValue: priority) ?? .normal }
        set { priority = newValue.rawValue }
    }
    public var destinationValues: [String] {
        destinationText.split(whereSeparator: { $0 == "," || $0 == "\n" || $0 == ";" }).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter {
            !$0.isEmpty
        }
    }
    public var needsDestinationText: Bool { [.host, .domain, .ip, .cidr].contains(destinationKind) }

    // MARK: ports
    public static func parsePorts(_ text: String) throws -> [PortRange] {
        // "8000 - 8100" is one range, although spaces separate ports.
        let parts = text.replacing(/\s*-\s*/, with: "-").split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init)
        var result: [PortRange] = []
        for part in parts {
            let pieces = part.split(separator: "-", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard pieces.count == 1 || pieces.count == 2, let low = UInt16(pieces[0]) else {
                throw PolicyError.invalid(tr("Port '%@' must be 0-65535 or a range such as 8000-8100.", part))
            }
            if pieces.count == 2 {
                guard let high = UInt16(pieces[1]) else { throw PolicyError.invalid(tr("Port '%@' must be 0-65535 or a range such as 8000-8100.", part)) }
                guard high >= low else { throw PolicyError.invalid(tr("The end of range '%@' is below its start.", part)) }
                result.append(PortRange(low, high))
            } else {
                result.append(PortRange(low))
            }
        }
        return result
    }
    public static func formatPorts(_ ranges: [PortRange]?) -> String {
        (ranges ?? []).map { $0.lower == $0.upper ? String($0.lower) : "\($0.lower)-\($0.upper)" }.joined(separator: ", ")
    }

    /// The file a program runs from, which is how the filter names it: an app's program, links followed and `/private` kept. What is not
    /// there stays as typed.
    static func programPath(_ typed: String) -> String {
        func real(_ path: String) -> String {
            guard let resolved = realpath(path, nil) else { return path }
            defer { free(resolved) }
            return String(cString: resolved)
        }
        let path = real(typed)
        return path.hasSuffix(".app") ? Bundle(path: path)?.executablePath.map(real) ?? path : path
    }

    // MARK: validation and conversion
    /// What a typed value is called in a message. Only these kinds take typed values.
    private var destinationWord: String {
        switch destinationKind {
        case .host: tr("hostname")
        case .domain: tr("domain")
        case .ip: tr("IP address")
        default: tr("IP range")
        }
    }
    /// Whether the value is one of the chosen kind. An address is spelled like a name but never is one, so a rule for names would keep it and
    /// never apply to it. The imports refuse it as well.
    private func fits(_ value: String) -> Bool {
        if [.host, .domain].contains(destinationKind) && IPAddressSyntax.isValid(value) { return false }
        return PolicyValidator.isValid(Destination(destinationKind, value))
    }
    public func validate(now: Date) -> [ValidationIssue] {
        var issues: [ValidationIssue] = []
        issues += process.issues("App")
        issues += via.issues("Via")
        if via.mode != .any && process.mode == .any {
            issues.append(.init(field: "Via", message: tr("“Via” only makes sense together with one app."), severity: .warning))
        }
        if !ports.trimmingCharacters(in: .whitespaces).isEmpty {
            do { _ = try Self.parsePorts(ports) } catch { issues.append(.init(field: "Ports", message: errorText(error), severity: .error)) }
        }
        if needsDestinationText {
            let values = destinationValues
            if values.isEmpty { issues.append(.init(field: "Remote", message: tr("Enter at least one %@.", destinationWord), severity: .error)) }
            for value in values where !fits(value) {
                issues.append(.init(field: "Remote", message: tr("'%@' is not a valid %@.", value, destinationWord), severity: .error))
            }
            if values.count > 1 {
                if destinationKind == .cidr {
                    issues.append(
                        .init(
                            field: "Remote", message: tr("An IP range takes a single value. Use an address list or separate rules for several ranges."),
                            severity: .error))
                } else {
                    var list = Destination(destinationKind)
                    list.values = values
                    if !PolicyValidator.isValid(list) {
                        issues.append(.init(field: "Remote", message: tr("These entries do not work together in one rule."), severity: .error))
                    }
                }
            }
        }
        if destinationKind != .any && !needsDestinationText && !destinationText.isEmpty {
            issues.append(.init(field: "Remote", message: tr("This choice needs no text, so the text is ignored."), severity: .warning))
        }
        if transport == .other && customProtocolNumber.isEmpty {
            issues.append(
                .init(field: "Protocol", message: tr("Enter the number of the other protocol, or choose TCP, UDP or ICMP."), severity: .error))
        }
        if !customProtocolNumber.isEmpty, UInt32(customProtocolNumber).map({ (1...255).contains($0) }) != true {
            issues.append(.init(field: "Protocol", message: tr("Protocol number must be 1-255."), severity: .error))
        } else if let problem = protocolProblem {
            issues.append(.init(field: "Protocol", message: problem, severity: .error))
        }
        if Lifetime(lifetimeKind, deadline: deadline).hasExpired(at: now) {
            issues.append(.init(field: "Lifetime", message: tr("The expiry is in the past, so the rule would never apply."), severity: .warning))
        }
        if lifetimeKind.requiresToken && lifetimeToken.trimmingCharacters(in: .whitespaces).isEmpty {
            issues.append(
                .init(
                    field: "Lifetime", message: tr("This duration needs the running app, login or start of the Mac it belongs to."),
                    severity: .error))
        }
        if restrictToUser && userID > 100_000 { issues.append(.init(field: "User", message: tr("Unusual user ID."), severity: .warning)) }
        if Int32(exactly: priority) == nil { issues.append(.init(field: "Priority", message: tr("Priority must fit a 32-bit integer."), severity: .error)) }
        return issues
    }
    /// Only the "expiry is in the past" warning depends on the time, so the checks for errors pass a time before any deadline.
    public var hasErrors: Bool { validate(now: .distantPast).contains { $0.severity == .error } }

    private var storedNotes: String? {
        let trimmed = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed.replacingOccurrences(of: RuleRepository.shownTimeoutMarker, with: RuleRepository.alertTimeoutMarker)
    }
    public func makeRule() throws -> Rule {
        if let first = validate(now: .distantPast).first(where: { $0.severity == .error }) { throw PolicyError.invalid("\(first.field): \(first.message)") }
        var rule = Rule(id: id, action: action, priority: priority)
        rule.enabled = enabled ? nil : false
        rule.groupID = groupID
        rule.profileID = profileID
        rule.process = process.pattern()
        rule.helper = via.pattern()
        rule.userID = restrictToUser ? userID : nil
        rule.direction = direction
        rule.transport = transport
        rule.protocolNumber = customProtocolNumber.isEmpty ? nil : UInt32(customProtocolNumber)
        rule.notes = storedNotes
        rule.requiresLocalIdentityBaseline = requiresLocalIdentityBaseline ? true : nil
        let portList = try Self.parsePorts(ports)
        rule.ports = portList.isEmpty ? nil : portList
        if destinationKind != .any {
            if needsDestinationText {
                let values = destinationValues
                // The engine requires `value` to be empty when a list is given.
                var destination = Destination(destinationKind, values.count == 1 ? values[0] : nil)
                if values.count > 1 { destination.values = values }
                rule.destination = destination
            } else {
                rule.destination = Destination(destinationKind)
            }
        }
        if lifetimeKind != .forever {
            let token = lifetimeToken.trimmingCharacters(in: .whitespaces)
            rule.lifetime = Lifetime(lifetimeKind, deadline: lifetimeKind == .untilDate ? deadline : nil, token: token.isEmpty ? nil : token)
        }
        rule.hideFromMonitor = hideFromMonitor ? true : nil
        rule.notify = notify ? true : nil
        rule.playSound = playSound ? true : nil
        rule.presentation = unshown.presentation
        rule.notificationCondition = unshown.notificationCondition
        rule.bpfTarget = unshown.bpfTarget
        rule.isApproved = unshown.isApproved
        return rule
    }
}

extension RuleDraft {
    /// Whether saving this would not leave the rule as `other` has it. The date only counts where the rule ends at one.
    func differs(from other: RuleDraft) -> Bool {
        var mine = self
        if mine.lifetimeKind != .untilDate { mine.deadline = other.deadline }
        return mine != other
    }

    /// Whether anything about the connections was chosen. Without that a new rule lets every app connect everywhere, which nobody asks for by
    /// pressing Return in an empty form. A name for a group or a note alone does not count.
    var isChosen: Bool {
        let fresh = RuleDraft(now: deadline)
        return action != fresh.action || process.mode != .any || via.mode != .any || restrictToUser || direction != fresh.direction || transport != nil
            || !customProtocolNumber.isEmpty || !ports.isEmpty || destinationKind != .any
    }

    /// This draft over a rule that changed meanwhile, say switched off in the list: what the person did not touch since `original` follows.
    func rebased(from original: RuleDraft, onto new: RuleDraft) -> RuleDraft {
        var result = self
        func follow<Value: Equatable>(_ field: WritableKeyPath<RuleDraft, Value>) {
            if self[keyPath: field] == original[keyPath: field] { result[keyPath: field] = new[keyPath: field] }
        }
        follow(\.action)
        follow(\.enabled)
        follow(\.priority)
        follow(\.groupID)
        follow(\.profileID)
        follow(\.process)
        follow(\.via)
        follow(\.restrictToUser)
        follow(\.userID)
        follow(\.direction)
        follow(\.transport)
        follow(\.customProtocolNumber)
        follow(\.notes)
        follow(\.requiresLocalIdentityBaseline)
        follow(\.ports)
        follow(\.destinationKind)
        follow(\.destinationText)
        follow(\.lifetimeKind)
        follow(\.deadline)
        follow(\.lifetimeToken)
        follow(\.hideFromMonitor)
        follow(\.notify)
        follow(\.playSound)
        follow(\.unshown)
        return result
    }

    /// A new rule as it was left, for the editor opened now: the list it is opened from decides the group and the profile, and one that was
    /// deleted meanwhile is let go.
    func resumed(in start: RuleDraft, groups: Set<String>, profiles: Set<String>) -> RuleDraft {
        var draft = self
        draft.groupID = start.groupID ?? groupID.flatMap { groups.contains($0) ? $0 : nil }
        draft.profileID = start.profileID ?? profileID.flatMap { profiles.contains($0) ? $0 : nil }
        return draft
    }

    /// Fills in the app and the place from what was dropped. Returns whether anything was of use.
    @discardableResult mutating func fill(from items: [Carried]) -> Bool {
        var used = false
        if let path = items.compactMap(\.app).first {
            // A rule knows an app by its program, and the Finder hands over the bundle around it.
            process = IdentityDraft(IdentityPattern(path: Self.programPath(path)))
            used = true
        }
        var seen: Set<String> = []
        let sites = items.flatMap(\.sites).filter { seen.insert($0).inserted }
        if !sites.isEmpty {
            // A rule takes names or addresses, not both. Dropped together they all go into the field: the check of the draft marks the
            // addresses, so nothing that was dropped goes missing unseen.
            destinationKind = sites.allSatisfy(IPAddressSyntax.isValid) ? .ip : .domain
            destinationText = sites.joined(separator: ", ")
            used = true
        }
        return used
    }

    /// The lifetimes the editor offers for a rule that now has `current`. One that ends with an app, a login or a restart needs the identifier of the
    /// very one it belongs to: a question knows it, the person at the editor does not. A rule that has such a lifetime keeps it.
    public static func offeredLifetimeKinds(current: LifetimeKind) -> [LifetimeKind] {
        LifetimeKind.selectableKinds.filter { !$0.requiresToken } + (current.requiresToken ? [current] : [])
    }
}
