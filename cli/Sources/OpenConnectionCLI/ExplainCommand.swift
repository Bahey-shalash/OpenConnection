import Foundation
import PolicyCore
import PolicyWire

/// `explain`: which rule or list decides about a server now, and what would without it.
enum ExplainCommand {
    static let spec = CommandSpec(
        "explain", summary: "Tell why a connection to a server is allowed, blocked or asked about.",
        options: [
            OptionSpec(
                "a", "app", value: "path",
                help: "The program that connects: an app or an executable. Without it no rule about a program counts. The answer is "
                    + "for the program started on its own, not inside another app such as a terminal."),
            OptionSpec("i", "address", value: "IP address", help: "The address the name has. Without it rules about addresses are left out."),
            OptionSpec("p", "port", value: "port", help: "The port (default 443)."), OptionSpec("u", "udp", help: "UDP instead of TCP."),
            OptionSpec("j", "json", help: "Print the answer as JSON.")
        ], positionals: [PositionalSpec("host-or-address", required: true)],
        notes: [
            "It asks the rules in force now. It opens no connection, looks nothing up, records nothing and uses no rule up.",
            "What a name points to (an alias) is known only from lookups your programs made while the service ran.",
            "Example: 'explain ads.example.com --app /Applications/Safari.app'."
        ])

    static func run(_ args: ParsedArguments, _ ctx: CommandContext) async throws {
        guard let target = args.positionals.first else { throw CLIError.usage("give a host name or an IP address") }
        var request = ExplainRequest(transport: args.flag("udp") ? .udp : .tcp)
        if isAddress(target) {
            guard args.value("address") == nil else { throw CLIError.usage("--address goes with a host name") }
            request.address = target
        } else {
            guard let name = HostArgument.name(target) else { throw CLIError.usage(HostArgument.refusal(of: target, or: "a host name", subdomains: false)) }
            request.host = name
        }
        if let address = args.value("address") {
            guard isAddress(address) else { throw CLIError.usage("'\(address)' is not an IP address") }
            request.address = address
        }
        if let text = args.value("port") {
            guard let port = UInt16(text), port > 0 else { throw CLIError.usage("'\(text)' is not a port") }
            request.port = port
        }
        request.process = try args.value("app").map(ctx.env.programIdentity)
        request.isAppleProgram = args.value("app").map(ctx.env.isAppleProgram)
        let service = try ctx.service()
        let reply = try named(try await service.explain(request), settings: try await service.settings().data)
        if args.flag("json") { return ctx.raw(try Format.json(reply)) }
        // What the reply leaves to the reader's own names; an answer without them is still an answer.
        let snapshot = try? await service.configuration(includeBlocklistRules: false)
        report(reply, request, configuration: snapshot?.configuration, ctx)
        if await needsProxy(reply, request, snapshot?.configuration, service) {
            ctx.out("The DNS proxy is not connected, so the name is not recognised and a rule that allows it by name does not apply now.")
        }
        if let host = request.host { await suggestException(host, reply, snapshot, service, ctx) }
    }

    /// The reply with the names the app gave the lists and groups; the service knows only a name on the group itself.
    private static func named(_ reply: ExplainReply, settings: Data) throws -> ExplainReply {
        func title(_ id: String, _ name: String?) throws -> String? { try GroupNames(settings: settings, groups: [RuleGroup(id: id, name: name)])[id] }
        func named(_ rule: ExplainedRule?) throws -> ExplainedRule? {
            guard var rule, let id = rule.groupID else { return rule }
            rule.groupName = try title(id, rule.groupName)
            return rule
        }
        var reply = reply
        if var lookup = reply.lookup {
            lookup.blockedBy = try named(lookup.blockedBy)
            lookup.otherwiseBlockedBy = try named(lookup.otherwiseBlockedBy)
            reply.lookup = lookup
        }
        reply.connection.rule = try named(reply.connection.rule)
        if var otherwise = reply.connectionOtherwise {
            otherwise.rule = try named(otherwise.rule)
            reply.connectionOtherwise = otherwise
        }
        reply.matching = try reply.matching.compactMap(named)
        for index in reply.exceptions.indices {
            reply.exceptions[index].groupName = try title(reply.exceptions[index].groupID, reply.exceptions[index].groupName)
        }
        return reply
    }

    private static func isAddress(_ text: String) -> Bool { PolicyValidator.isValid(Destination(.ip, text)) }

    private static func report(_ reply: ExplainReply, _ request: ExplainRequest, configuration: Configuration?, _ ctx: CommandContext) {
        func title(_ profile: String) -> String { configuration?.profiles.first { $0.id == profile }?.name ?? profile }
        // The reply has only the action, which says nothing about a rule that only presents connections.
        func effect(_ rule: ExplainedRule) -> String { configuration?.policy.rules.rule(rule.ruleID).map(RuleCommand.effect) ?? rule.action.rawValue }
        if let active = reply.activeProfileID { ctx.out("Profile in force: \(title(active)).") }
        let target = request.host ?? request.address ?? ""
        if let lookup = reply.lookup { report(lookup, target, ctx) }
        ctx.out("Connection: \(verb(reply.connection.action)) by \(source(reply.connection)).")
        if let other = reply.connectionOtherwise { ctx.out("  Without that: \(verb(other.action)) by \(source(other)).") }
        let decider = reply.connection.rule?.ruleID
        for rule in reply.matching where rule.ruleID != decider { ctx.out("  Also matches: \(describe(rule)) (\(effect(rule))).") }
        for item in reply.exceptions {
            let end = item.exception.expiresAt.map { " until \(Format.timestamp($0, zone: ctx.env.timeZone))" } ?? ""
            let limit = item.exception.profiles.map { ", only in \($0.map(title).joined(separator: ", "))" } ?? ""
            ctx.out("Exception in effect: \(item.groupName ?? item.groupID) leaves out \(item.exception.name)\(end)\(limit) (ID \(item.exception.id)).")
        }
        if request.process == nil { ctx.out("Rules about a program were not considered; name one with --app.") }
        if let note = request.process.flatMap({ RuleCommand.insideAnotherApp($0.path) }) { ctx.out(note) }
        if !reply.addressRulesChecked { ctx.out("Rules about IP addresses were not considered; give one with --address.") }
    }

    private static func report(_ lookup: ExplainedLookup, _ target: String, _ ctx: CommandContext) {
        if !lookup.blockingEnabled {
            ctx.out("Name lookup: not checked, because blocking by name is off.")
        } else if let rule = lookup.blockedBy {
            func cause(_ rule: ExplainedRule, _ alias: String?) -> String {
                "blocked by \(describe(rule))" + (alias.map { ", because \(target) points to \($0)" } ?? "") + "."
            }
            ctx.out("Name lookup: \(cause(rule, lookup.blockedAlias)) A program that asks the system for \(target) gets no address.")
            ctx.out("  Without that: " + (lookup.otherwiseBlockedBy.map { cause($0, lookup.otherwiseBlockedAlias) } ?? "answered."))
        } else if let aliases = lookup.aliases {
            ctx.out("Name lookup: answered, also with what it pointed to in the last lookup seen: \(aliases.joined(separator: ", ")).")
        } else {
            ctx.out("Name lookup: \(target) itself is not blocked. If it points to a name that is, the lookup is blocked; no such name was seen yet.")
        }
    }

    /// A name allows a connection only when the DNS proxy saw it looked up: the program's own word for it does not.
    private static func needsProxy(
        _ reply: ExplainReply, _ request: ExplainRequest, _ configuration: Configuration?, _ service: any ServiceAPI
    ) async -> Bool {
        guard request.host != nil, reply.connection.action == .allow, let id = reply.connection.rule?.ruleID,
            let kind = configuration?.policy.rules.rule(id)?.destination?.kind, kind == .host || kind == .domain
        else { return false }
        return (try? await service.filterVerification())?.dnsProxyConnected == false
    }

    /// The command that leaves the name out of the lists that block it. A rule of the user's that blocks it too is named above.
    private static func suggestException(
        _ host: String, _ reply: ExplainReply, _ snapshot: ConfigurationSnapshot?, _ service: any ServiceAPI, _ ctx: CommandContext
    ) async {
        let verdicts = [reply.connection, reply.connectionOtherwise].compactMap { $0 }.filter { $0.action == .deny }.map(\.rule)
        let deciders = [reply.lookup?.blockedBy, reply.lookup?.otherwiseBlockedBy] + verdicts
        let lists = Set(deciders.compactMap { $0 }.filter(\.isBlocklist).compactMap(\.groupID)).sorted()
        guard !lists.isEmpty else { return }
        let names = await argumentNames(snapshot, service)
        ctx.out(
            "To leave only this name out of what blocks it: openconnection list-exception --add \(host)"
                + lists.map { " --list \(quoted(names[$0] ?? $0))" }.joined())
    }
    /// What `--list` takes for each blocklist: its name where that means this list only. Without the lists the IDs do.
    private static func argumentNames(_ snapshot: ConfigurationSnapshot?, _ service: any ServiceAPI) async -> [String: String] {
        guard let snapshot else { return [:] }
        let groups = (snapshot.configuration.policy.groups ?? []).filter(\.isBlocklist)
        guard let names = try? await GroupNames.load(from: service, for: groups) else { return [:] }
        let items = groups.map { ($0.id, names[$0.id]) }
        return groups.reduce(into: [:]) { result, group in
            guard let name = names[group.id], (try? ManagementCommands.match(name, in: items, what: "blocklist")) == group.id else { return }
            result[group.id] = name
        }
    }
    private static func quoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    private static func verb(_ action: Action) -> String {
        switch action {
        case .allow: "allowed"
        case .deny: "blocked"
        case .ask: "asked about"
        }
    }
    private static func source(_ verdict: ExplainedVerdict) -> String { verdict.rule.map(describe) ?? "no rule (\(verdict.reason))" }
    private static func describe(_ rule: ExplainedRule) -> String {
        guard rule.isBlocklist else {
            return "rule \(rule.ruleID)" + (rule.groupName.map { " in \($0)" } ?? "") + (rule.destination.map { " for \($0)" } ?? "")
        }
        return "blocklist \(rule.groupName ?? rule.groupID ?? "") (entry \(rule.destination ?? rule.ruleID))"
    }
}
