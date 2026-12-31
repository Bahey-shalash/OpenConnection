import Foundation

public struct LSRulesExportOptions: Sendable {
    /// Write eligible deny rules as `denied-remote-*` entries. nil chooses automatically: only for blocklist groups.
    public var shortForm: Bool?
    /// `.lsrules` has no "any direction" value. When true, a rule without a direction is written as an incoming and an
    /// outgoing rule (only the outgoing one for hostname and domain rules, which cannot match incoming connections).
    /// When false such a rule is left out and reported, because writing one direction would change what it matches.
    public var splitAnyDirection: Bool
    /// Throw `LSRulesError.lossy` instead of returning a report that contains lost information.
    public var failOnLoss: Bool
    public init(shortForm: Bool? = nil, splitAnyDirection: Bool = false, failOnLoss: Bool = false) {
        self.shortForm = shortForm
        self.splitAnyDirection = splitAnyDirection
        self.failOnLoss = failOnLoss
    }
}

public struct LSRulesExportResult: Sendable {
    public var document: LSRulesDocument
    public var data: Data
    public var report: LSRulesExportReport
}

/// Writes one PolicyCore rule group as `.lsrules`. A rule is exported only if the file can state it without
/// changing what it matches; otherwise it is omitted and reported. Presentation-only flags are dropped with a report entry.
public enum LSRulesExporter {
    public static func export(_ policy: Policy, groupID: String, options: LSRulesExportOptions = LSRulesExportOptions()) throws -> LSRulesExportResult {
        _ = try PolicyValidator.validate(policy)
        guard let group = policy.groups?.first(where: { $0.id == groupID }) else { throw PolicyError.invalid("Unknown group \(groupID)") }
        var findings: [LSRulesFinding] = []
        var converted: [(rule: LSRulesRule, id: String)] = []
        var omitted = 0
        var anyDirectionBlocklistEntries = 0
        findings.append(contentsOf: groupStateFindings(group))
        for rule in policy.rules.rules(inGroup: groupID) {
            if let result = convert(rule, group: group, options: options, findings: &findings, anyDirectionBlocklistEntries: &anyDirectionBlocklistEntries) {
                converted.append(contentsOf: result.map { ($0, rule.id) })
            } else {
                omitted += 1
            }
        }
        if anyDirectionBlocklistEntries > 0 {
            findings.append(
                LSRulesFinding(
                    kind: .note, path: "group \(groupID)", key: "direction",
                    message:
                        "\(anyDirectionBlocklistEntries) blocklist entr\(anyDirectionBlocklistEntries == 1 ? "y has" : "ies have") no direction; "
                        + "the denied-remote-* short form is an outgoing deny, so it was written that way"
                ))
        }

        var document = LSRulesDocument(name: group.name ?? group.id, description: group.descriptionText)
        if group.name == nil {
            findings.append(
                LSRulesFinding(kind: .note, path: "group \(groupID)", key: "name", message: "the group has no name; its ID was written as the .lsrules name"))
        }
        let fold = options.shortForm ?? group.isBlocklist
        var remaining = converted.map(\.rule)
        if fold {
            let candidates = remaining.enumerated().compactMap { index, rule in shortFormEntry(rule).map { (index, rule, $0) } }
            let template = notesTemplate(candidates.map { ($0.1, $0.2.text) })
            var folded = Set<Int>()
            var domains = Set<String>()
            var hosts = Set<String>()
            var addresses = Set<String>()
            for (index, rule, entry) in candidates where noteMatches(rule.notes, template: template, entry: entry.text) {
                folded.insert(index)
                switch entry.kind {
                case .domain: domains.insert(entry.text)
                case .host: hosts.insert(entry.text)
                case .address: addresses.insert(entry.text)
                }
            }
            document.deniedDomains = domains.sorted()
            document.deniedHosts = hosts.sorted()
            document.deniedAddresses = addresses.compactMap { try? LSRulesSyntax.parseSpecification($0) }.sorted(by: LSRulesSyntax.intervalPrecedes).map(
                LSRulesSyntax.intervalString)
            document.deniedNotes = folded.isEmpty ? nil : template
            remaining = remaining.enumerated().filter { !folded.contains($0.offset) }.map(\.element)
        }
        document.rules = remaining

        let report = LSRulesExportReport(findings: findings, exportedRuleCount: converted.count, omittedRuleCount: omitted)
        if options.failOnLoss, report.hasLoss { throw LSRulesError.lossy(report.lossFindings) }
        return LSRulesExportResult(document: document, data: document.serialized(), report: report)
    }

    /// Group-level state the file has no key for: entries switched off in a blocklist and profiles that switch the group off.
    /// The entries are still written, so each one is reported.
    private static func groupStateFindings(_ group: RuleGroup) -> [LSRulesFinding] {
        let path = "group \(group.id)"
        var result: [LSRulesFinding] = []
        let disabled = [("disabledDomains", group.disabledDomains), ("disabledHosts", group.disabledHosts), ("disabledIPRanges", group.disabledIPRanges)]
        for (key, entries) in disabled {
            for entry in entries ?? [] {
                result.append(
                    LSRulesFinding(
                        kind: .lossy, path: path, key: key,
                        message: "\"\(entry)\" is switched off in the group, but .lsrules cannot say that; it was written as an active entry"))
            }
        }
        for exception in group.exceptions ?? [] {
            result.append(
                LSRulesFinding(
                    kind: .lossy, path: path, key: "exceptions",
                    message: "the list leaves out \"\(exception.name)\", but .lsrules cannot say that; the file blocks it"))
        }
        if let profiles = group.disabledInProfiles, !profiles.isEmpty {
            result.append(
                LSRulesFinding(
                    kind: .lossy, path: path, key: "disabledInProfiles",
                    message:
                        "the group is switched off in profile(s) \(profiles.sorted().joined(separator: ", ")), but .lsrules has no profiles; "
                        + "it applies in every one"))
        }
        return result
    }

    // MARK: Short form

    private enum EntryKind { case domain, host, address }
    private struct ShortFormEntry {
        var kind: EntryKind
        var text: String
    }

    /// A rule the blocklist short form can state exactly: a single-entry outgoing deny for any process, nothing else.
    private static func shortFormEntry(_ rule: LSRulesRule) -> ShortFormEntry? {
        guard rule.action == .deny, !rule.disabled, rule.priority == .regular, rule.process == .any, rule.via == nil,
            rule.direction == .outgoing, rule.ports == nil, rule.protocolNumber == nil
        else { return nil }
        switch rule.remote {
        case .hosts(let names) where names.count == 1: return ShortFormEntry(kind: .host, text: names[0])
        case .domains(let names) where names.count == 1: return ShortFormEntry(kind: .domain, text: names[0])
        case .addresses(let intervals) where intervals.count == 1: return ShortFormEntry(kind: .address, text: intervals[0])
        default: return nil
        }
    }
    /// The `denied-remote-notes` template that lets the most candidates fold, or nil when entries without notes are the
    /// largest group. Ties prefer a template over none, then the smaller template text, so the choice is deterministic.
    private static func notesTemplate(_ candidates: [(LSRulesRule, String)]) -> String? {
        var counts: [String?: Int] = [:]
        for (rule, entry) in candidates {
            guard let notes = rule.notes else {
                counts[nil, default: 0] += 1
                continue
            }
            let template = notes.contains(entry) ? notes.replacingOccurrences(of: entry, with: LSRulesSyntax.placeholder) : notes
            if noteMatches(notes, template: template, entry: entry) { counts[template, default: 0] += 1 }
        }
        let best = counts.sorted { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value > rhs.value }
            switch (lhs.key, rhs.key) {
            case let (l?, r?): return l < r
            case (_?, nil): return true
            default: return false
            }
        }.first
        return best?.key
    }
    private static func noteMatches(_ notes: String?, template: String?, entry: String) -> Bool {
        guard let template else { return notes == nil }
        return notes == template.replacingOccurrences(of: LSRulesSyntax.placeholder, with: entry)
    }

    // MARK: Rule conversion

    private static func convert(
        _ rule: Rule, group: RuleGroup, options: LSRulesExportOptions, findings: inout [LSRulesFinding], anyDirectionBlocklistEntries: inout Int
    ) -> [LSRulesRule]? {
        let path = "rule \(rule.id)"
        var blockers: [(key: String, reason: String)] = []
        if rule.userID != nil {
            blockers.append(("userID", "the process owner has no documented .lsrules key, so the rule would match processes of every user"))
        }
        if rule.profileID != nil { blockers.append(("profileID", ".lsrules has no profile key, so the rule would apply in every profile")) }
        if let lifetime = rule.lifetime, lifetime.kind != .forever { blockers.append(("lifetime", "a temporary rule would become permanent")) }
        if rule.requiresLocalIdentityBaseline == true { blockers.append(("requiresLocalIdentityBaseline", "the stricter identity check has no .lsrules key")) }
        if let presentation = rule.presentation {
            blockers.append(
                ("presentation", "a \(presentation.rawValue) rule has no .lsrules form, and as an ordinary rule it would allow or block the connection"))
        }
        if rule.bpfTarget == true { blockers.append(("bpfTarget", "the BPF expression has no .lsrules key")) }

        var out = LSRulesRule()
        switch pattern(rule.process) {
        case .success(let value): out.process = value.map { .identifier($0) } ?? .any
        case .failure(let problem): blockers.append(("process", problem.reason))
        }
        switch pattern(rule.helper) {
        case .success(let value): out.via = value
        case .failure(let problem): blockers.append(("helper", problem.reason))
        }

        var noteNormalization: String?
        switch rule.destination?.kind ?? .any {
        case .any: out.remote = .any
        case .localNetwork: out.remote = .localNet
        case .multicast: out.remote = .multicast
        case .broadcast: out.remote = .broadcast
        case .bonjour: out.remote = .bonjour
        case .host, .domain:
            let kind = rule.destination?.kind ?? .host
            let names = rule.destination?.allValues.compactMap(LSRulesSyntax.canonicalHostname) ?? []
            if names.isEmpty || names.count != rule.destination?.allValues.count { blockers.append(("destination", "hostname is not representable")) }
            let unique = Array(Set(names)).sorted()
            out.remote = kind == .host ? .hosts(unique) : .domains(unique)
        case .ip, .cidr:
            let specs = rule.destination?.allValues ?? []
            if let set = try? IPAddressSet(specs), let ranges = LSRulesSyntax.intervalStrings(set) {
                out.remote = .addresses(ranges)
                if rule.destination?.kind == .cidr { noteNormalization = "CIDR block written as the documented dash range" }
            } else {
                blockers.append(("destination", "address list is not representable"))
            }
        }

        switch rule.direction {
        case .some(let direction): out.direction = direction
        case .none:
            if group.isBlocklist {
                out.direction = .outgoing
                anyDirectionBlocklistEntries += 1
            } else if !options.splitAnyDirection {
                blockers.append(
                    (
                        "direction",
                        ".lsrules has no \"any direction\" value, and writing one direction would change what the rule matches (use the split "
                            + "option to write both)"
                    ))
            }
        }
        out.action = rule.action
        let priority = rule.priority ?? 0
        if priority < 0 {
            blockers.append(("priority", "a priority below regular has no .lsrules value"))
        } else if priority > 1 {
            out.priority = .high
            findings.append(
                LSRulesFinding(
                    kind: .lossy, path: path, key: "priority",
                    message:
                        "priority \(priority) was written as \"high\"; the format has only regular and high, so the order among high-priority rules is not kept"
                ))
        } else {
            out.priority = priority == 1 ? .high : .regular
        }
        out.disabled = rule.enabled == false
        if let ports = rule.ports { out.ports = LSRulesSyntax.merge(ports.map { LSRulesPortRange($0.lower, $0.upper) }) }
        switch (rule.transport, rule.protocolNumber) {
        case (_, .some(let number)): out.protocolNumber = UInt8(exactly: number)
        case (.tcp?, nil): out.protocolNumber = 6
        case (.udp?, nil): out.protocolNumber = 17
        case (.icmp?, nil): out.protocolNumber = 1
        default: break
        }
        out.notes = rule.notes

        if !blockers.isEmpty {
            for blocker in blockers {
                findings.append(
                    LSRulesFinding(kind: .omittedRule, path: path, key: blocker.key, message: "rule left out: \(blocker.reason)", ruleSkipped: true))
            }
            return nil
        }
        for (flag, key) in [(rule.hideFromMonitor, "hideFromMonitor"), (rule.notify, "notify"), (rule.playSound, "playSound")] where flag == true {
            findings.append(
                LSRulesFinding(kind: .lossy, path: path, key: key, message: "\(key) has no .lsrules key and was dropped; the rule itself was exported"))
        }
        if let noteNormalization { findings.append(LSRulesFinding(kind: .normalized, path: path, key: "destination", message: noteNormalization)) }

        guard rule.direction == nil, !group.isBlocklist else { return [out] }
        var outgoing = out
        outgoing.direction = .outgoing
        if case .hosts = out.remote {
            findings.append(
                LSRulesFinding(
                    kind: .note, path: path, key: "direction", message: "written as an outgoing rule only: hostname rules cannot match incoming connections"))
            return [outgoing]
        }
        if case .domains = out.remote {
            findings.append(
                LSRulesFinding(
                    kind: .note, path: path, key: "direction", message: "written as an outgoing rule only: domain rules cannot match incoming connections"))
            return [outgoing]
        }
        var incoming = out
        incoming.direction = .incoming
        findings.append(
            LSRulesFinding(
                kind: .note, path: path, key: "direction",
                message:
                    "written as an incoming and an outgoing rule; direction-specific rules rank above both-direction rules, so ties may resolve differently"))
        return [incoming, outgoing]
    }

    private struct PatternProblem: Error { var reason: String }

    /// nil on success means any process.
    private static func pattern(_ pattern: IdentityPattern?) -> Result<String?, PatternProblem> {
        guard let pattern else { return .success(nil) }
        if pattern.requireTrustedSignature == true { return .failure(PatternProblem(reason: "the trusted-signature requirement has no .lsrules key")) }
        let value: String
        if let property = pattern.identifyingProperty {
            let parts =
                property.hasPrefix("identifier.")
                ? property.dropFirst("identifier.".count).split(separator: "/", omittingEmptySubsequences: false).map(String.init) : []
            let consistent =
                property.hasPrefix("/")
                ? (pattern.path == nil || pattern.path == property) && pattern.codeIdentifier == nil && pattern.teamIdentifier == nil
                : pattern.path == nil && (pattern.teamIdentifier == nil || parts.first == pattern.teamIdentifier)
                    && (pattern.codeIdentifier == nil || (parts.count > 1 && parts[1] == pattern.codeIdentifier))
            guard consistent else { return .failure(PatternProblem(reason: "path, Code ID fields and identifying property disagree")) }
            value = property
        } else if let path = pattern.path, pattern.teamIdentifier == nil, pattern.codeIdentifier == nil {
            value = path
        } else if let team = pattern.teamIdentifier, let code = pattern.codeIdentifier, pattern.path == nil {
            value = "identifier.\(team)/\(code)"
        } else {
            return .failure(PatternProblem(reason: "this combination of path, team and code identifier is not a single path or Code ID"))
        }
        if let problem = LSRulesSyntax.processProblem(value) { return .failure(PatternProblem(reason: "process \"\(value)\": \(problem)")) }
        return .success(value)
    }
}
