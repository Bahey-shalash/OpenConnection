import Foundation
import PolicyCore
import PolicyWire

/// `list-exception`: the names chosen blocklists leave out (`RuleGroup.exceptions`).
enum ListExceptionCommand {
    static let spec = CommandSpec(
        "list-exception", summary: "Let one name through chosen blocklists, or list and remove such exceptions.",
        options: [
            OptionSpec("a", "add", value: "name", help: "Leave this name out of the lists given with --list."),
            OptionSpec("r", "remove", value: "exception ID", repeatable: true, help: "Remove the exception, from the lists given with --list or from all."),
            OptionSpec("l", "list", value: "blocklist", repeatable: true, help: "The blocklist (name or ID)."),
            OptionSpec("p", "profile", value: "profile name", repeatable: true, help: "With --add: only while this profile is active."),
            OptionSpec("u", "until", value: "date", help: "With --add: the exception ends at this time."),
            OptionSpec("s", "subdomains", help: "With --add: every name below it too. Without this only the name itself."),
            OptionSpec("j", "json", help: "List as JSON.")
        ],
        notes: [
            "An exception allows nothing by itself: another list, a rule of yours or the mode can still block the name. An answer the DNS proxy gave "
                + "in the last 30 seconds can be repeated, and programs may keep a blocked answer for a minute.",
            "Example: 'list-exception --add login.example.com --list \"Privacy list\" --until 2027-01-31'."
        ])

    static func run(_ args: ParsedArguments, _ ctx: CommandContext) async throws {
        let removals = args.all("remove")
        if let name = args.value("add") {
            guard removals.isEmpty else { throw CLIError.usage("--add and --remove exclude each other") }
            try await add(name, args, ctx)
            return
        }
        guard args.all("profile").isEmpty, args.value("until") == nil, !args.flag("subdomains") else {
            throw CLIError.usage("--profile, --until and --subdomains need --add")
        }
        if removals.isEmpty { try await list(args, ctx) } else { try await remove(removals, args, ctx) }
    }

    /// The blocklists `--list` names; every one when none is named.
    private static func lists(
        _ args: ParsedArguments, _ snapshot: ConfigurationSnapshot, _ service: any ServiceAPI
    ) async throws -> ([RuleGroup], GroupNames) {
        let all = (snapshot.configuration.policy.groups ?? []).filter(\.isBlocklist)
        let names = try await GroupNames.load(from: service, for: all)
        let wanted = try args.all("list").map { try ManagementCommands.match($0, in: all.map { ($0.id, names[$0.id]) }, what: "blocklist") }
        return (wanted.isEmpty ? all : all.filter { wanted.contains($0.id) }, names)
    }

    private static func add(_ text: String, _ args: ParsedArguments, _ ctx: CommandContext) async throws {
        guard !args.all("list").isEmpty else { throw CLIError.usage("--add needs --list: an exception is made for chosen blocklists") }
        guard let name = HostnameNormalizer.aceName(text, trailingDot: .stripOne), name.contains("."), !PolicyValidator.isValid(Destination(.ip, name)) else {
            throw CLIError.usage("'\(text)' is not a host name")
        }
        let expiry = try args.value("until").map { try Format.parseDate($0, zone: ctx.env.timeZone) }
        if let expiry, expiry <= ctx.env.now() { throw CLIError.usage("--until is in the past") }
        let service = try ctx.service()
        let snapshot = try await service.configuration(includeBlocklistRules: false)
        let known = snapshot.configuration.profiles.map { ($0.id, Optional($0.name)) }
        let profiles = try args.all("profile").map { try ManagementCommands.match($0, in: known, what: "profile") }
        var operations: [ConfigurationOperation] = []
        var lines: [String] = []
        let (chosen, titles) = try await lists(args, snapshot, service)
        for var group in chosen {
            var exceptions = group.exceptions ?? []
            let exception = ListException(
                id: freeID(for: name, in: exceptions), name: name, includesSubdomains: args.flag("subdomains") ? true : nil,
                profiles: profiles.isEmpty ? nil : Array(Set(profiles)).sorted(), expiresAt: expiry)
            exceptions.append(exception)
            group.exceptions = exceptions
            operations.append(.upsertGroup(group))
            lines.append("\(titles.title(group.id)) no longer blocks \(describe(exception, snapshot, ctx)). ID: \(exception.id)")
        }
        _ = try await service.updateConfiguration(ConfigurationChange(expectedRevision: snapshot.revision, operations: operations))
        lines.forEach { ctx.out($0) }
    }

    /// The name itself, or the name with the first free number behind it.
    private static func freeID(for name: String, in exceptions: [ListException]) -> String {
        let taken = Set(exceptions.map(\.id))
        guard taken.contains(name) else { return name }
        return (2...).lazy.map { "\(name)-\($0)" }.first { !taken.contains($0) } ?? name
    }

    private static func remove(_ ids: [String], _ args: ParsedArguments, _ ctx: CommandContext) async throws {
        let service = try ctx.service()
        let snapshot = try await service.configuration(includeBlocklistRules: false)
        var found: Set<String> = []
        var operations: [ConfigurationOperation] = []
        var lines: [String] = []
        let (chosen, titles) = try await lists(args, snapshot, service)
        for var group in chosen {
            let doomed = (group.exceptions ?? []).filter { ids.contains($0.id) }
            guard !doomed.isEmpty else { continue }
            found.formUnion(doomed.map(\.id))
            let left = (group.exceptions ?? []).filter { !ids.contains($0.id) }
            group.exceptions = left.isEmpty ? nil : left
            operations.append(.upsertGroup(group))
            lines += doomed.map { "\(titles.title(group.id)) has no exception for \($0.name) any more" }
        }
        let missing = ids.filter { !found.contains($0) }
        guard missing.isEmpty else { throw CLIError.failure("no list exception with ID " + missing.joined(separator: ", ")) }
        _ = try await service.updateConfiguration(ConfigurationChange(expectedRevision: snapshot.revision, operations: operations))
        lines.forEach { ctx.out($0) }
    }

    private static func list(_ args: ParsedArguments, _ ctx: CommandContext) async throws {
        struct Row: Codable {
            var id: String
            var list: String
            var name: String
            var includesSubdomains: Bool
            var profiles: [String]?
            var expiresAt: Date?
            var ended: Bool
        }
        let service = try ctx.service()
        let snapshot = try await service.configuration(includeBlocklistRules: false)
        let now = ctx.env.now()
        let (chosen, titles) = try await lists(args, snapshot, service)
        let rows = chosen.flatMap { group in
            (group.exceptions ?? []).map {
                Row(
                    id: $0.id, list: group.id, name: $0.name, includesSubdomains: $0.includesSubdomains == true, profiles: $0.profiles, expiresAt: $0.expiresAt,
                    ended: $0.hasExpired(at: now))
            }
        }
        if args.flag("json") {
            ctx.out(try Format.json(rows))
        } else if rows.isEmpty {
            ctx.out("No list exceptions.")
        } else {
            ctx.out(
                Format.table(
                    ["ID", "NAME", "LIST", "PROFILES", "UNTIL"],
                    rows.map { row in
                        [
                            row.id, row.name + (row.includesSubdomains ? " and below" : ""), titles.title(row.list),
                            row.profiles.map { profileNames($0, snapshot) } ?? "all",
                            row.expiresAt.map { Format.timestamp($0, zone: ctx.env.timeZone) + (row.ended ? " (ended)" : "") } ?? "you remove it"
                        ]
                    }))
        }
    }

    private static func profileNames(_ ids: [String], _ snapshot: ConfigurationSnapshot) -> String {
        ids.map { id in snapshot.configuration.profiles.first { $0.id == id }?.name ?? id }.joined(separator: ", ")
    }
    private static func describe(_ exception: ListException, _ snapshot: ConfigurationSnapshot, _ ctx: CommandContext) -> String {
        var text = exception.name + (exception.includesSubdomains == true ? " and the names below it" : "")
        if let profiles = exception.profiles { text += " in \(profileNames(profiles, snapshot))" }
        if let expiry = exception.expiresAt { text += " until \(Format.timestamp(expiry, zone: ctx.env.timeZone))" }
        return text
    }
}
