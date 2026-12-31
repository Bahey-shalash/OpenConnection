import Foundation
import CryptoKit

public struct LSRulesImportOptions: Sendable {
    public enum UnknownKeys: String, Sendable {
        /// Any key the documentation does not list makes the file invalid (the strict default).
        case reject
        /// Unknown keys are ignored but each one appears in the report as an `unknownKey` finding.
        case reportAndIgnore
    }
    /// Identifier of the PolicyCore rule group that receives the rules.
    public var groupID: String
    public var unknownKeys: UnknownKeys
    /// Create a blocklist group (recovered blocklist semantics) instead of an ordinary one. Only valid for
    /// files that consist of `denied-remote-*` entries, because blocklist entries are global outgoing denies.
    public var asBlocklistGroup: Bool
    /// Throw `LSRulesError.lossy` instead of returning a report that contains lost information.
    public var failOnLoss: Bool
    public init(groupID: String, unknownKeys: UnknownKeys = .reject, asBlocklistGroup: Bool = false, failOnLoss: Bool = false) {
        self.groupID = groupID
        self.unknownKeys = unknownKeys
        self.asBlocklistGroup = asBlocklistGroup
        self.failOnLoss = failOnLoss
    }
}

public struct LSRulesImportResult: Sendable {
    public var group: RuleGroup
    public var rules: [Rule]
    public var document: LSRulesDocument
    public var report: LSRulesImportReport
}

public struct LSRulesValidation: Sendable {
    public var issues: [LSRulesIssue]
    public var report: LSRulesImportReport?
    public var isValid: Bool { issues.isEmpty }
}

public enum LSRulesImporter {
    // MARK: Entry points

    /// Strictly parses `.lsrules` bytes and maps them to PolicyCore rules plus an explicit report.
    public static func `import`(_ data: Data, options: LSRulesImportOptions) throws -> LSRulesImportResult {
        let json = try StrictJSON.parse(data)
        var parser = LSRulesParser(unknownKeys: options.unknownKeys)
        guard let document = parser.document(json), parser.issues.isEmpty else { throw LSRulesError.invalid(parser.issues) }
        return try map(document, parserFindings: parser.findings, options: options)
    }

    /// Maps an already validated document (for example one produced by the exporter) to PolicyCore rules.
    public static func map(_ document: LSRulesDocument, parserFindings: [LSRulesFinding] = [], options: LSRulesImportOptions) throws -> LSRulesImportResult {
        guard !options.groupID.isEmpty else { throw LSRulesError.invalid([LSRulesIssue(path: "", message: "group ID must not be empty")]) }
        if options.asBlocklistGroup, !document.rules.isEmpty {
            throw LSRulesError.invalid([LSRulesIssue(path: "rules", message: "a blocklist group can hold only denied-remote-* entries, not a rules array")])
        }
        let group = RuleGroup(
            id: options.groupID, enabled: true, isBlocklist: options.asBlocklistGroup, name: document.name, descriptionText: document.description)
        var findings = parserFindings
        var issues: [LSRulesIssue] = []
        var candidates: [(path: String, rule: Rule)] = []
        var skipped = 0
        for (index, source) in document.rules.enumerated() {
            let path = "rules[\(index)]"
            if let rule = ordinaryRule(source, path: path, findings: &findings) { candidates.append((path, rule)) } else { skipped += 1 }
        }
        let blocklistDirection: Direction? = options.asBlocklistGroup ? nil : .outgoing
        func shortForm(_ entries: [String], key: String, destination: (String) -> Destination) {
            for (index, entry) in entries.enumerated() {
                var rule = Rule(id: "", action: .deny, destination: destination(entry))
                rule.direction = blocklistDirection
                rule.notes = document.deniedNotes.map { $0.replacingOccurrences(of: LSRulesSyntax.placeholder, with: entry) }
                candidates.append(("\(key)[\(index)]", rule))
            }
        }
        shortForm(document.deniedDomains, key: "denied-remote-domains") { Destination(.domain, $0) }
        shortForm(document.deniedHosts, key: "denied-remote-hosts") { Destination(.host, $0) }
        shortForm(document.deniedAddresses, key: "denied-remote-addresses") { Self.addressDestination([$0]) }
        if document.deniedNotes != nil, document.deniedDomains.isEmpty, document.deniedHosts.isEmpty, document.deniedAddresses.isEmpty {
            findings.append(
                LSRulesFinding(
                    kind: .note, path: "denied-remote-notes", key: "denied-remote-notes",
                    message: "no denied-remote-* list is present, so the notes template is not used"))
        }

        var rules: [Rule] = []
        var seen: [String: (path: String, index: Int)] = [:]
        var duplicates = 0
        for (path, candidate) in candidates {
            var rule = candidate
            rule.id = try ruleID(for: rule, groupID: options.groupID)
            rule.groupID = options.groupID
            if let first = seen[rule.id] {
                duplicates += 1
                findings.append(LSRulesFinding(kind: .duplicate, path: path, message: "identical to \(first.path); the repeat was dropped"))
                // One of the two was in force in the source.
                if rule.enabled != false { rules[first.index].enabled = nil }
                continue
            }
            do { try check(rule, in: group) } catch {
                issues.append(LSRulesIssue(path: path, message: "PolicyCore rejects this rule: \(error)"))
                continue
            }
            seen[rule.id] = (path, rules.count)
            rules.append(rule)
        }
        guard issues.isEmpty else { throw LSRulesError.invalid(issues) }
        _ = try PolicyValidator.validate(Policy(rules: rules, groups: [group]))

        let sourceCount = document.rules.count + document.deniedDomains.count + document.deniedHosts.count + document.deniedAddresses.count
        let report = LSRulesImportReport(
            findings: findings, sourceRuleCount: sourceCount, importedRuleCount: rules.count, skippedRuleCount: skipped + duplicates)
        if options.failOnLoss, report.hasLoss { throw LSRulesError.lossy(report.lossFindings) }
        return LSRulesImportResult(group: group, rules: rules, document: document, report: report)
    }

    private static func check(_ rule: Rule, in group: RuleGroup) throws {
        _ = try PolicyValidator.validate(Policy(rules: [rule], groups: [group]))
        guard group.isBlocklist, let destination = rule.destination, destination.kind == .ip else { return }
        guard try !destination.allValues.contains(where: BlocklistAddressLimit.isExceeded) else {
            throw PolicyError.invalid("the entry covers too much of the address space for a blocklist")
        }
    }

    /// Non-throwing check for command-line and UI use: lists every problem rather than the first.
    public static func validate(_ data: Data, options: LSRulesImportOptions = LSRulesImportOptions(groupID: "validation")) -> LSRulesValidation {
        do {
            let result = try `import`(data, options: options)
            return LSRulesValidation(issues: [], report: result.report)
        } catch let LSRulesError.invalid(issues) {
            return LSRulesValidation(issues: issues, report: nil)
        } catch let LSRulesError.lossy(findings) {
            return LSRulesValidation(issues: findings.map { LSRulesIssue(path: $0.path, message: $0.message) }, report: nil)
        } catch {
            return LSRulesValidation(issues: [LSRulesIssue(path: "", message: "\(error)")], report: nil)
        }
    }

    /// Merges an import into a policy with one of the existing strategies (retain-existing, prefer-imported,
    /// replace-group). A missing target group is created from the imported group; an existing group keeps its
    /// kind and enabled state. Group name and description are filled in when absent (always replaced by replace-group).
    public static func apply(_ result: LSRulesImportResult, to policy: Policy, strategy: RuleImportStrategy) throws -> Policy {
        var base = policy
        var groups = base.groups ?? []
        if let index = groups.firstIndex(where: { $0.id == result.group.id }) {
            guard groups[index].isBlocklist == result.group.isBlocklist else {
                throw PolicyError.invalid(
                    "Existing group \(result.group.id) is \(groups[index].isBlocklist ? "a blocklist" : "an ordinary group"); the import is the other kind")
            }
            if strategy == .replaceGroup || groups[index].name == nil { groups[index].name = result.group.name }
            if strategy == .replaceGroup || groups[index].descriptionText == nil { groups[index].descriptionText = result.group.descriptionText }
        } else {
            groups.append(result.group)
        }
        base.groups = groups
        return try RuleImporter.merge(result.rules, into: base, groupID: result.group.id, strategy: strategy)
    }

    // MARK: Mapping

    /// Stable, content-derived ID: the same file content in the same group always yields the same rule IDs.
    /// The enabled state is excluded so toggling `disabled` keeps a rule's identity.
    static func ruleID(for rule: Rule, groupID: String) throws -> String {
        var canonical = rule
        canonical.id = ""
        canonical.groupID = nil
        canonical.enabled = nil
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try RuleIdentity.id(prefix: "lsrules-", seed: Data(groupID.utf8) + [0]) { try encoder.encode(canonical) }
    }

    static func addressDestination(_ intervals: [String]) -> Destination {
        if intervals.count == 1, !intervals[0].contains(where: { "-/".contains($0) }) { return Destination(.ip, intervals[0]) }
        var destination = Destination(.ip)
        destination.values = intervals
        return destination
    }

    static func pattern(_ value: String) -> IdentityPattern {
        var pattern = IdentityPattern()
        pattern.identifyingProperty = value
        if value.hasPrefix("/") { pattern.path = value }
        return pattern
    }

    private static func ordinaryRule(_ source: LSRulesRule, path: String, findings: inout [LSRulesFinding]) -> Rule? {
        let destination: Destination
        switch source.remote {
        case .any: destination = Destination(.any)
        case .localNet: destination = Destination(.localNetwork)
        case .multicast: destination = Destination(.multicast)
        case .broadcast: destination = Destination(.broadcast)
        case .bonjour: destination = Destination(.bonjour)
        case .bpf:
            findings.append(
                LSRulesFinding(
                    kind: .unsupported, path: path + ".remote", key: "remote",
                    message:
                        "\"bpf\" (Berkeley Packet Filter) is documented, but PolicyCore has no destination kind for it; the rule was skipped, not approximated",
                    ruleSkipped: true))
            return nil
        case .hosts(let list), .domains(let list):
            var named = Destination(source.remote == .hosts(list) ? .host : .domain)
            if list.count == 1 { named.value = list[0] } else { named.values = list }
            destination = named
        case .addresses(let list): destination = addressDestination(list)
        }
        var rule = Rule(id: "", action: source.action, priority: source.priority == .high ? 1 : 0, destination: destination)
        if source.disabled { rule.enabled = false }
        if case .identifier(let value) = source.process { rule.process = pattern(value) }
        if let via = source.via { rule.helper = pattern(via) }
        rule.direction = source.direction
        rule.notes = source.notes
        rule.ports = source.ports.map { $0.map { PortRange($0.lower, $0.upper) } }
        if let number = source.protocolNumber {
            switch number {
            case 1: rule.transport = .icmp
            case 6: rule.transport = .tcp
            case 17: rule.transport = .udp
            default:
                rule.transport = .other
                rule.protocolNumber = UInt32(number)
            }
        }
        if source.direction == .incoming, [.host, .domain].contains(destination.kind) {
            findings.append(
                LSRulesFinding(
                    kind: .note, path: path,
                    message:
                        "hostname and domain rules match only outgoing connections, because the remote name of an incoming connection is not known "
                        + "reliably; this incoming rule can never match"
                ))
        }
        return rule
    }
}

// MARK: - Strict document parser

struct LSRulesParser {
    var issues: [LSRulesIssue] = []
    var findings: [LSRulesFinding] = []
    let unknownKeys: LSRulesImportOptions.UnknownKeys

    private mutating func issue(_ path: String, _ message: String) { issues.append(LSRulesIssue(path: path, message: message)) }

    private mutating func checkKeys(_ object: [String: JSONValue], known: Set<String>, path: String) {
        for key in object.keys.sorted() where !known.contains(key) {
            let keyPath = path.isEmpty ? key : path + "." + key
            var message = "\"\(key)\" is not a key of the documented .lsrules format"
            if key == "owner" {
                message += " (the process owner me/system/anyone exists in the app, but has no documented file key; Rule.userID is an exact user ID)"
            }
            switch unknownKeys {
            case .reject: issue(keyPath, message)
            case .reportAndIgnore: findings.append(LSRulesFinding(kind: .unknownKey, path: keyPath, key: key, message: message + "; ignored"))
            }
        }
    }

    private mutating func string(_ object: [String: JSONValue], _ key: String, path: String) -> String? {
        guard let value = object[key] else { return nil }
        guard case .string(let text) = value else {
            issue(path.isEmpty ? key : path + "." + key, "must be a string, found \(value.kindName)")
            return nil
        }
        return text
    }

    private mutating func stringArray(_ value: JSONValue, path: String, allowSingle: Bool) -> [String]? {
        switch value {
        case .string(let text) where allowSingle: return [text]
        case .array(let items):
            var result: [String] = []
            for (index, item) in items.enumerated() {
                guard case .string(let text) = item else {
                    issue("\(path)[\(index)]", "must be a string, found \(item.kindName)")
                    return nil
                }
                result.append(text)
            }
            return result
        default:
            issue(path, "must be \(allowSingle ? "a string or an array of strings" : "an array of strings"), found \(value.kindName)")
            return nil
        }
    }

    mutating func document(_ json: JSONValue) -> LSRulesDocument? {
        guard case .object(let top) = json else {
            issue("", "the top level must be a JSON object, found \(json.kindName)")
            return nil
        }
        checkKeys(top, known: LSRulesSyntax.topLevelKeys, path: "")
        var document = LSRulesDocument()
        document.name = string(top, "name", path: "")
        document.description = string(top, "description", path: "")
        document.deniedNotes = string(top, "denied-remote-notes", path: "")
        let hasContent = ["rules", "denied-remote-domains", "denied-remote-hosts", "denied-remote-addresses"].contains { top[$0] != nil }
        if !hasContent { issue("", "the file needs a \"rules\" array or at least one denied-remote-* list") }

        if let value = top["rules"] {
            if case .array(let items) = value {
                for (index, item) in items.enumerated() { if let rule = rule(item, path: "rules[\(index)]") { document.rules.append(rule) } }
            } else {
                issue("rules", "must be an array of rule dictionaries, found \(value.kindName)")
            }
        }
        document.deniedDomains = shortForm(top["denied-remote-domains"], key: "denied-remote-domains") { LSRulesSyntax.canonicalHostname($0) }
        document.deniedHosts = shortForm(top["denied-remote-hosts"], key: "denied-remote-hosts") { LSRulesSyntax.canonicalHostname($0) }
        document.deniedAddresses = shortAddresses(top["denied-remote-addresses"])
        return document
    }

    // Blocklist short form

    private mutating func shortForm(_ value: JSONValue?, key: String, canonical: (String) -> String?) -> [String] {
        guard let value, let entries = stringArray(value, path: key, allowSingle: false) else { return [] }
        var seen = Set<String>()
        var result: [String] = []
        var duplicates = 0
        for (index, entry) in entries.enumerated() {
            guard let name = canonical(entry) else {
                issue(
                    "\(key)[\(index)]",
                    "\"\(entry)\" is not a valid \(key.hasSuffix("domains") ? "domain name" : "hostname") (letters, digits, hyphens or "
                        + "underscores, internationalised names are converted to punycode; give IP addresses in denied-remote-addresses)"
                )
                continue
            }
            if seen.insert(name).inserted { result.append(name) } else { duplicates += 1 }
        }
        if duplicates > 0 {
            findings.append(LSRulesFinding(kind: .duplicate, path: key, message: "\(duplicates) repeated entr\(duplicates == 1 ? "y" : "ies") ignored"))
        }
        return result.sorted()
    }

    private mutating func shortAddresses(_ value: JSONValue?) -> [String] {
        let key = "denied-remote-addresses"
        guard let value, let entries = stringArray(value, path: key, allowSingle: false) else { return [] }
        var seen = Set<IPAddressSet.Interval>()
        var result: [IPAddressSet.Interval] = []
        var duplicates = 0
        var cidr = 0
        for (index, entry) in entries.enumerated() {
            do {
                let interval = try LSRulesSyntax.parseSpecification(entry)
                if entry.contains("/") { cidr += 1 }
                if seen.insert(interval).inserted { result.append(interval) } else { duplicates += 1 }
            } catch { issue("\(key)[\(index)]", "\(error)") }
        }
        if duplicates > 0 {
            findings.append(LSRulesFinding(kind: .duplicate, path: key, message: "\(duplicates) repeated entr\(duplicates == 1 ? "y" : "ies") ignored"))
        }
        if cidr > 0 {
            findings.append(
                LSRulesFinding(
                    kind: .extensionSyntax, path: key,
                    message:
                        "\(cidr) CIDR entr\(cidr == 1 ? "y" : "ies") accepted although the documentation describes only single addresses and dash "
                        + "ranges; stored as inclusive ranges"
                ))
        }
        return result.sorted(by: LSRulesSyntax.intervalPrecedes).map(LSRulesSyntax.intervalString)
    }

    // Rules

    private mutating func rule(_ value: JSONValue, path: String) -> LSRulesRule? {
        guard case .object(let object) = value else {
            issue(path, "must be a dictionary, found \(value.kindName)")
            return nil
        }
        let before = issues.count
        checkKeys(object, known: LSRulesSyntax.ruleKeys, path: path)
        var rule = LSRulesRule()

        if let text = string(object, "process", path: path) {
            if text == "any" {
                rule.process = .any
            } else if let problem = LSRulesSyntax.processProblem(text) {
                issue(path + ".process", "\"\(text)\": \(problem)")
            } else {
                rule.process = .identifier(text)
            }
        } else if object["process"] == nil {
            issue(path + ".process", "missing; use \"any\" to match every process")
        }

        if let text = string(object, "via", path: path) {
            if text == "any" {
                issue(path + ".via", "\"any\" is not a helper path; omit the key instead")
            } else if let problem = LSRulesSyntax.processProblem(text) {
                issue(path + ".via", "\"\(text)\": \(problem)")
            } else {
                rule.via = text
            }
        }

        rule.remote = remote(object, path: path)

        if let text = string(object, "direction", path: path) {
            if let direction = Direction(rawValue: text) {
                rule.direction = direction
            } else {
                issue(path + ".direction", "\"\(text)\" is not \"incoming\" or \"outgoing\"")
            }
        }
        if let text = string(object, "action", path: path) {
            if let action = Action(rawValue: text) {
                rule.action = action
            } else {
                issue(path + ".action", "\"\(text)\" is not \"allow\", \"deny\" or \"ask\"")
            }
        }
        if let text = string(object, "priority", path: path) {
            if let priority = LSRulesPriority(rawValue: text) {
                rule.priority = priority
            } else {
                issue(path + ".priority", "\"\(text)\" is not \"regular\" or \"high\"")
            }
        }
        if let flag = object["disabled"] {
            if case .bool(let disabled) = flag { rule.disabled = disabled } else { issue(path + ".disabled", "must be a boolean, found \(flag.kindName)") }
        }
        if let text = string(object, "ports", path: path) {
            do {
                rule.ports = try LSRulesSyntax.parsePorts(text)
                if let ports = rule.ports, LSRulesSyntax.portsString(ports).filter({ $0 != " " }) != text.filter({ $0 != " " }) {
                    findings.append(
                        LSRulesFinding(
                            kind: .normalized, path: path + ".ports", key: "ports",
                            message: "\"\(text)\" stored as \"\(LSRulesSyntax.portsString(ports))\" (sorted, overlaps merged)"))
                }
            } catch { issue(path + ".ports", "\(error)") }
        }
        if let text = string(object, "protocol", path: path) {
            do { rule.protocolNumber = try LSRulesSyntax.parseProtocol(text) } catch { issue(path + ".protocol", "\(error)") }
        }
        rule.notes = string(object, "notes", path: path)
        return issues.count == before ? rule : nil
    }

    private mutating func remote(_ object: [String: JSONValue], path: String) -> LSRulesRemote {
        let present = LSRulesSyntax.remoteKeys.filter { object[$0] != nil }
        guard present.count == 1, let key = present.first, let value = object[key] else {
            issue(
                path,
                present.isEmpty
                    ? "no remote endpoint; give exactly one of remote, remote-hosts, remote-domains, remote-addresses"
                    : "more than one remote endpoint key (\(present.joined(separator: ", "))); give exactly one")
            return .any
        }
        let keyPath = path + "." + key
        switch key {
        case "remote":
            guard case .string(let text) = value else {
                issue(keyPath, "must be a string, found \(value.kindName)")
                return .any
            }
            switch text {
            case "any": return .any
            case "local-net": return .localNet
            case "multicast": return .multicast
            case "broadcast": return .broadcast
            case "bonjour": return .bonjour
            case "bpf": return .bpf
            default:
                issue(keyPath, "\"\(text)\" is not one of any, local-net, multicast, broadcast, bonjour, bpf")
                return .any
            }
        case "remote-addresses":
            guard case .string(let text) = value else {
                issue(keyPath, "must be a string, found \(value.kindName)")
                return .any
            }
            var intervals: [IPAddressSet.Interval] = []
            for (index, spec) in text.split(separator: ",", omittingEmptySubsequences: false).enumerated() {
                do { intervals.append(try LSRulesSyntax.parseSpecification(String(spec))) } catch { issue(keyPath, "entry \(index + 1): \(error)") }
            }
            // An interval such as `::/80` ends at an IPv4-mapped address and cannot be stored as a range. Without a word it would become "any".
            guard !intervals.isEmpty, let set = try? IPAddressSet(intervals.map(LSRulesSyntax.intervalString)) else {
                issue(keyPath, "\"\(text)\" cannot be stored as ranges of one address family")
                return .any
            }
            let canonical = set.intervals.map(LSRulesSyntax.intervalString)
            if text.contains("/") {
                findings.append(
                    LSRulesFinding(
                        kind: .extensionSyntax, path: keyPath, key: "remote-addresses",
                        message: "CIDR notation is not described by the documentation; accepted and stored as an inclusive range"))
            }
            if canonical.joined(separator: ",") != text.filter({ $0 != " " }) {
                findings.append(
                    LSRulesFinding(
                        kind: .normalized, path: keyPath, key: "remote-addresses",
                        message: "\"\(text)\" stored as \"\(canonical.joined(separator: ", "))\" (ordered, overlapping and adjacent ranges merged)"))
            }
            return .addresses(canonical)
        default:
            guard let names = stringArray(value, path: keyPath, allowSingle: true) else { return .any }
            guard !names.isEmpty else {
                issue(keyPath, "must not be empty")
                return .any
            }
            var canonical: [String] = []
            for (index, name) in names.enumerated() {
                guard let normalized = LSRulesSyntax.canonicalHostname(name) else {
                    issue(
                        names.count == 1 && value.kindName == "string" ? keyPath : "\(keyPath)[\(index)]",
                        "\"\(name)\" is not a valid \(key == "remote-domains" ? "domain name" : "hostname") (letters, digits, hyphens or "
                            + "underscores, internationalised names are converted to punycode; give IP addresses in remote-addresses)"
                    )
                    continue
                }
                canonical.append(normalized)
            }
            let unique = Array(Set(canonical)).sorted()
            if unique.count != canonical.count {
                findings.append(
                    LSRulesFinding(kind: .duplicate, path: keyPath, key: key, message: "\(canonical.count - unique.count) repeated name(s) ignored"))
            }
            if unique.count == canonical.count, unique != names {
                findings.append(LSRulesFinding(kind: .normalized, path: keyPath, key: key, message: "names stored lowercase without trailing dot, sorted"))
            }
            return key == "remote-hosts" ? .hosts(unique) : .domains(unique)
        }
    }
}
