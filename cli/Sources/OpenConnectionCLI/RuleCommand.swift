import Foundation
import PolicyCore
import PolicyWire

/// `rule`: list, add, remove and switch the rules that are not entries of a blocklist. The service decides what this caller may change.
enum RuleCommand {
    static let spec = CommandSpec(
        "rule", summary: "List, add, remove, enable or disable rules.",
        options: [
            OptionSpec(
                "a", "app", value: "path",
                help: "With add: the program the rule is about, an app or an executable. A tool started inside an app, such as in a terminal, counts "
                    + "as that app, and the rule does not apply to it there."),
            OptionSpec("s", "subdomains", help: "With add: include the names below the host name."),
            OptionSpec("p", "port", value: "port", help: "With add: only this port."), OptionSpec("t", "tcp", help: "With add: only TCP."),
            OptionSpec("u", "udp", help: "With add: only UDP."),
            OptionSpec(nil, "for", value: "time", help: "With add: the rule ends after this long, such as 30m, 2h or 1d."),
            OptionSpec(nil, "all-users", help: "With add: a rule for every user of this Mac, not only yours."),
            OptionSpec("j", "json", help: "With list: print JSON.")
        ],
        positionals: [PositionalSpec("list|add|remove|enable|disable"), PositionalSpec("argument", variadic: true)],
        notes: [
            "list (the default) shows the rules without the entries of blocklists.",
            "add takes allow, deny or ask, then a host name, an address, a range such as 10.0.0.0/8, or 'any' (only with --app).",
            "remove, enable and disable take rule IDs. If one is unknown, nothing changes.",
            "Changing needs the permission to change rules, and a change that lets more through also the one to reduce the protection "
                + "(see: openconnection restrictions).",
            "Example: 'rule add deny ads.example.com --subdomains', then 'rule remove <ID>'."
        ])

    private static let addOptions = ["app", "subdomains", "port", "tcp", "udp", "for", "all-users"]

    static func run(_ args: ParsedArguments, _ ctx: CommandContext) async throws {
        let verb = args.positionals.first ?? "list"
        let rest = Array(args.positionals.dropFirst())
        if verb != "add" { try LogCommands.refuse(args, addOptions, for: "rule \(verb)") }
        if verb != "list" { try LogCommands.refuse(args, ["json"], for: "rule \(verb)") }
        switch verb {
        case "list":
            guard rest.isEmpty else { throw CLIError.usage("rule list takes no argument") }
            try await list(args, ctx)
        case "add": try await add(rest, args, ctx)
        case "remove", "enable", "disable": try await change(verb, rest, ctx)
        default: throw CLIError.usage("give list, add, remove, enable or disable")
        }
    }

    private static func list(_ args: ParsedArguments, _ ctx: CommandContext) async throws {
        let snapshot = try await ctx.service().configuration(includeBlocklistRules: false)
        let blocklists = Set((snapshot.configuration.policy.groups ?? []).filter(\.isBlocklist).map(\.id))
        let all = snapshot.configuration.policy.rules
        // The JSON has every rule; the table shows a pair once, as the app does.
        let rules = all.filter { !($0.groupID.map(blocklists.contains) ?? false) && (args.flag("json") || !all.isSecond($0.id)) }
        if args.flag("json") { return ctx.raw(try Format.json(rules)) }
        if rules.isEmpty { return ctx.out("No rules.") }
        let groups = try await GroupNames.load(from: try ctx.service(), for: snapshot.configuration.policy.groups ?? [])
        let profiles = Dictionary(snapshot.configuration.profiles.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        ctx.raw(
            Format.table(
                ["ID", "ACTION", "STATE", "DESTINATION", "PORTS", "USER", "GROUP", "ONLY", "PROGRAM"],
                rules.map { row($0, groups, limits($0, profiles, ctx)) }))
    }
    /// What narrows a rule beyond its destination, ports and program, and when it ends.
    private static func limits(_ rule: Rule, _ profiles: [String: String], _ ctx: CommandContext) -> String {
        var limits: [String] = []
        if rule.direction == .incoming { limits.append("incoming") }
        if let transport = rule.transport { limits.append(transport.rawValue) }
        if let number = rule.protocolNumber { limits.append("protocol \(number)") }
        if let profile = rule.profileID { limits.append("in \(profiles[profile] ?? profile)") }
        if let helper = rule.helper { limits.append("via \(name(of: helper))") }
        switch rule.lifetime?.kind {
        case nil, .forever: break
        case .once: limits.append("once")
        case .untilDate:
            let word = rule.lifetime?.hasExpired(at: ctx.env.now()) == true ? "ended" : "until"
            limits.append("\(word) \(rule.lifetime?.deadline.map { Format.timestamp($0, zone: ctx.env.timeZone) } ?? "a date")")
        case .untilProcessExit: limits.append("until the program quits")
        case .untilLogout, .untilLogin: limits.append("until logout")
        case .untilRestart: limits.append("until restart")
        }
        return limits.isEmpty ? "-" : limits.joined(separator: ", ")
    }
    private static func name(of program: IdentityPattern) -> String {
        program.path ?? program.codeIdentifier ?? program.teamIdentifier.map { "team \($0)" } ?? program.identifyingProperty ?? "any"
    }
    private static func row(_ rule: Rule, _ groups: GroupNames, _ limits: String) -> [String] {
        let ports = rule.ports?.map { $0.lower == $0.upper ? "\($0.lower)" : "\($0.lower)-\($0.upper)" }.joined(separator: ",")
        return [
            rule.id, effect(of: rule), rule.enabled == false ? "disabled" : "enabled", destination(rule.destination), ports ?? "any",
            rule.userID.map(String.init) ?? "all", rule.groupID.map(groups.title) ?? "-", limits, rule.process.map(name) ?? "any"
        ]
    }
    /// What the rule does. One of the notify, sound or hide matcher decides nothing, whatever its action says.
    static func effect(of rule: Rule) -> String {
        switch rule.presentation {
        case nil: rule.action.rawValue
        case .notify: "notify"
        case .playSound: "sound"
        case .hideFromMonitor: "hide"
        }
    }
    private static func destination(_ destination: Destination?) -> String {
        guard let destination else { return "any" }
        let value = destination.values?.joined(separator: ",") ?? destination.value
        return value.map { destination.kind == .domain ? "\($0) and below" : $0 } ?? destination.kind.rawValue
    }

    // MARK: adding

    private static func add(_ words: [String], _ args: ParsedArguments, _ ctx: CommandContext) async throws {
        guard words.count == 2, let action = Action(rawValue: words[0]) else {
            throw CLIError.usage("give 'rule add' allow, deny or ask and then a host name, an address, a range or 'any'")
        }
        var rule = Rule(id: UUID().uuidString.lowercased(), action: action, destination: try destination(words[1], args))
        rule.direction = .outgoing
        rule.transport = try transport(args)
        if let text = args.value("port") {
            guard let port = UInt16(text), port > 0 else { throw CLIError.usage("'\(text)' is not a port") }
            rule.ports = [PortRange(port)]
        }
        if let text = args.value("for") {
            rule.lifetime = Lifetime(.untilDate, deadline: ctx.env.now().addingTimeInterval(try Format.parseDuration(text)))
        }
        let program = try args.value("app").map(ctx.env.programIdentity)
        let service = try ctx.service()
        rule.userID = args.flag("all-users") ? nil : service.principal.userID
        let revision = try await service.revisions().revision
        // As the app writes them: a block of a developer's program is two rules, by path and by signature.
        let rules = program.map { ProgramNames($0).rules(from: rule) } ?? [rule]
        _ = try await service.updateConfiguration(ConfigurationChange(expectedRevision: revision, operations: rules.map { .upsertRule($0) }))
        ctx.out("Added rule \(rule.id): \(action.rawValue) \(words[1])\(program.map { " for \($0.path)" } ?? "").")
        if let note = program.flatMap({ insideAnotherApp($0.path) }) { ctx.out(note) }
    }
    /// A rule with a program and no helper does not match the program inside another app, which is whom the filter then sees. Said for what is
    /// not an app itself.
    static func insideAnotherApp(_ path: String) -> String? {
        guard !path.contains(".app/Contents/MacOS/") else { return nil }
        let name = (path as NSString).lastPathComponent
        return "Started inside an app, such as in a terminal, \(name) counts as that app, and a rule about \(name) alone does not apply to it there."
    }
    /// nil for 'any', which needs a program: without one it would decide about everything this Mac does.
    private static func destination(_ text: String, _ args: ParsedArguments) throws -> Destination? {
        if text == "any" {
            guard args.value("app") != nil, !args.flag("subdomains") else {
                throw CLIError.usage("'any' needs --app and goes without --subdomains; for every program use 'mode' or Block All")
            }
            return nil
        }
        let address = Destination(text.contains("/") ? .cidr : .ip, text)
        if PolicyValidator.isValid(address) {
            guard !args.flag("subdomains") else { throw CLIError.usage("--subdomains goes with a host name") }
            return address
        }
        guard !text.contains("/"), let name = HostArgument.name(text) else {
            throw CLIError.usage(HostArgument.refusal(of: text, or: "a host name, an address or a range", subdomains: true))
        }
        return Destination(args.flag("subdomains") ? .domain : .host, name)
    }
    private static func transport(_ args: ParsedArguments) throws -> Transport? {
        switch (args.flag("tcp"), args.flag("udp")) {
        case (true, true): throw CLIError.usage("--tcp and --udp exclude each other; without either the rule covers both")
        case (true, false): .tcp
        case (false, true): .udp
        case (false, false): nil
        }
    }
    // MARK: removing and switching

    private static func change(_ verb: String, _ ids: [String], _ ctx: CommandContext) async throws {
        guard !ids.isEmpty else { throw CLIError.usage("rule \(verb) needs a rule ID (see: openconnection rule list)") }
        let service = try ctx.service()
        let snapshot = try await service.configuration(includeBlocklistRules: false)
        let known = Set(snapshot.configuration.policy.rules.map(\.id))
        let missing = ids.filter { !known.contains($0) }
        guard missing.isEmpty else { throw CLIError.failure("no rule with ID " + missing.joined(separator: ", ")) }
        var seen = Set<String>()
        let asked = ids.filter { seen.insert($0).inserted }
        // The two rules of a pair are switched and removed together; either ID stands for both.
        let operations: [ConfigurationOperation] = snapshot.configuration.policy.rules.withPartners(asked).map {
            verb == "remove" ? .deleteRule(id: $0) : .setRuleEnabled(id: $0, enabled: verb == "enable")
        }
        let count = Set(asked.map { snapshot.configuration.policy.rules.isSecond($0) ? RulePair.first(of: $0) : $0 }).count
        _ = try await service.updateConfiguration(ConfigurationChange(expectedRevision: snapshot.revision, operations: operations))
        let done = verb == "remove" ? "Removed" : verb == "enable" ? "Enabled" : "Disabled"
        ctx.out("\(done) \(count) \(count == 1 ? "rule" : "rules").")
    }
}
