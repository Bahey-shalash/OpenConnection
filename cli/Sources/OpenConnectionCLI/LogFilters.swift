import PolicyCore
import PolicyWire

/// What `log` and `log-traffic` were asked to show.
extension LogCommands {
    struct Filters {
        var process: String?, host: String?, outcome: String?, rule: String?
        /// The other rule of the two that a block of a program is (`RulePair`). The service asks for one rule only, so with two it is not asked.
        private(set) var partner: String?
        var askedRule: String? { partner == nil ? rule : nil }
        func wants(_ id: String?) -> Bool { rule == nil || id == rule || id != nil && id == partner }
        mutating func findPartner(_ service: any ServiceAPI) async throws {
            guard let rule else { return }
            let rules = try await service.configuration(includeBlocklistRules: false).configuration.policy.rules
            partner = rules.withPartners([rule]).first { $0 != rule }
        }
        init(_ args: ParsedArguments) throws {
            process = args.value("process")
            host = args.value("host")
            rule = args.value("rule")
            outcome = args.value("outcome")?.lowercased()
            if let o = outcome, !["allowed", "denied"].contains(o) { throw CLIError.usage("--outcome must be allowed or denied") }
        }
    }
    /// Whether the program's path holds the `--process` text and the host name or the address holds the `--host` text.
    static func matches(process: String, via: String? = nil, host: String?, address: String?, _ f: Filters) -> Bool {
        if let p = f.process, ![process, via ?? ""].contains(where: { $0.localizedCaseInsensitiveContains(p) }) { return false }
        if let h = f.host, !((host ?? "").localizedCaseInsensitiveContains(h) || (address ?? "").localizedCaseInsensitiveContains(h)) { return false }
        return true
    }
    static func matches(_ e: LogEntry, _ f: Filters) -> Bool {
        if !matches(process: e.process, via: e.via, host: e.reportedHost ?? e.host, address: e.remote, f) { return false }
        if let o = f.outcome, e.outcome != o { return false }
        if !f.wants(e.rule) { return false }
        return true
    }
}
