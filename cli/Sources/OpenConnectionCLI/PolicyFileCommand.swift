import Foundation
import PolicyCore
import PolicyWire

/// `policy-file`: check a folder of blocklists, compare it with the lists in force, apply it, and write one.
enum PolicyFileCommand {
    static let spec = CommandSpec(
        "policy-file", summary: "Check, compare, apply or write a folder of plain blocklists with one JSON file.",
        options: [
            OptionSpec("n", "name", value: "host name", help: "Without the service: tell what the folder's lists do with this name."),
            OptionSpec("p", "profile", value: "profile", help: "With --name: while this profile of the file is active."),
            OptionSpec("d", "diff", help: "Compare with the lists in force and print the approval code. Changes nothing."),
            OptionSpec("a", "apply", value: "approval code", help: "Apply exactly the change --diff showed."),
            OptionSpec(nil, "allow-unblocking", help: "With --apply: agree that something blocked now gets through."),
            OptionSpec("e", "export", help: "Write the lists in force as a policy file with this name, and the lists beside it."),
            OptionSpec("l", "list", value: "blocklist", repeatable: true, help: "With --export: these blocklists instead of those a policy file made."),
            OptionSpec("v", "verbose", help: "Show every name instead of the first ten."), OptionSpec("j", "json", help: "With --diff: print JSON.")
        ], positionals: [PositionalSpec("policy file", required: true)],
        notes: [
            "Editing the files changes nothing until --apply. A file whose mode is \"preview\" cannot be applied.",
            "--apply first writes the lists it replaces to the folder 'previous' beside the policy file and prints the command that goes back.",
            "Lists that a policy file made and this one does not have are removed. Other lists and all rules are left alone.",
            "Example: 'policy-file lists/policy.json --diff', then 'policy-file lists/policy.json --apply 1a2b3c4d5e6f7a8b'."
        ])

    static func run(_ args: ParsedArguments, _ ctx: CommandContext) async throws {
        guard let path = args.positionals.first else { throw CLIError.usage("name the policy file") }
        let actions = [args.value("name") != nil, args.flag("diff"), args.value("apply") != nil, args.flag("export")]
        guard actions.count(where: { $0 }) <= 1 else { throw CLIError.usage("--name, --diff, --apply and --export exclude each other") }
        for (option, action, given) in [
            ("--profile", "--name", args.value("profile") != nil && !actions[0]), ("--json", "--diff", args.flag("json") && !actions[1]),
            ("--allow-unblocking", "--apply", args.flag("allow-unblocking") && !actions[2]), ("--list", "--export", !args.all("list").isEmpty && !actions[3])
        ] where given { throw CLIError.usage("\(option) needs \(action)") }
        if args.flag("export") { return try await export(to: path, args, ctx) }
        let folder = try read(path, ctx)
        if let name = args.value("name") { return try look(up: name, in: folder, args, ctx) }
        if args.flag("diff") { return try await compare(folder, args, ctx) }
        if let code = args.value("apply") { return try await apply(folder, code, args, ctx) }
        check(folder, args, ctx)
    }

    // MARK: reading

    struct Folder {
        var path: String
        var file: PolicyFile
        var lists: [PolicyFileList]
        var directory: String { (path as NSString).deletingLastPathComponent }
    }
    /// The policy file and all its lists. One that cannot be read, or holds no name, fails the whole command: nothing works with a part.
    private static func read(_ path: String, _ ctx: CommandContext) throws -> Folder {
        let directory = (path as NSString).deletingLastPathComponent
        do {
            let file = try PolicyFile(parsing: try ctx.env.readFile(path))
            let isPublicSuffix = ctx.env.publicSuffixTest() ?? { _ in false }
            let lists = try file.lists.map { try PolicyFileList($0, data: try ctx.env.readListFile($0.path, directory), isPublicSuffix: isPublicSuffix) }
            return Folder(path: path, file: file, lists: lists)
        } catch let error as PolicyFileError { throw CLIError.failure("\(path) cannot be used:\n\(error)") }
    }

    /// The lines of a list that were not used, with the reason where one is known.
    static func rejected(_ list: PolicyFileList) -> [String] {
        list.rejectedLines.map { line in "line \(line)" + (list.publicSuffixes[line].map { ": \($0) would block every site under it" } ?? "") }
    }
    /// Said once with a check or a comparison, so that a silent tool means the names were looked at.
    private static func noteMissingSuffixes(_ ctx: CommandContext) {
        guard ctx.env.publicSuffixTest() == nil else { return }
        ctx.err("This copy of the tool cannot tell names such as co.uk, which would block every site under them. The service refuses them on --apply.")
    }

    private static func check(_ folder: Folder, _ args: ParsedArguments, _ ctx: CommandContext) {
        for list in folder.lists {
            var parts = ["\(list.names.count) names"]
            if !list.repeatedLines.isEmpty { parts.append("\(list.repeatedLines.count) repeated lines") }
            if list.removedByList > 0 { parts.append("\(list.removedByList) names taken out by its own @@ lines") }
            ctx.out("\(list.source.id) (\(list.source.path)): " + parts.joined(separator: ", "))
            show(rejected(list), as: "rejected", args, ctx)
        }
        noteMissingSuffixes(ctx)
        ctx.out("Exceptions: \(folder.file.exceptions.count). Profiles: \(folder.file.profiles.keys.sorted().joined(separator: ", ")).")
        ctx.out(
            folder.file.mode == .preview
                ? "Valid. The mode is preview, so it cannot be applied." : "Valid. Nothing was applied; --diff shows what it would change.")
    }

    /// What each list does with a name, decided by the matcher the DNS proxy uses, on the folder's own lists and profiles only.
    private static func look(up text: String, in folder: Folder, _ args: ParsedArguments, _ ctx: CommandContext) throws {
        guard let name = HostnameNormalizer.aceName(text, trailingDot: .stripOne) else { throw CLIError.usage("'\(text)' is not a host name") }
        let profile = args.value("profile")
        if let profile, folder.file.profiles[profile] == nil { throw CLIError.failure("the policy file has no profile '\(profile)'") }
        let empty = Configuration(policy: Policy(rules: []))
        var deniers: [String] = []
        for list in folder.lists {
            let one = try PolicyFilePlan(folder.file, lists: [list], current: empty).applied(to: empty)
            let engine = try PolicyEngine(policy: one.policy(forProfile: profile))
            let decision = DNSBlockMatcher(engine: engine).decision(name: name, process: nil, now: ctx.env.now())
            if let entry = decision.flatMap({ engine.explain(ruleID: $0.ruleID) })?.destination {
                deniers.append(list.source.id)
                ctx.out("\(list.source.id): blocks \(name) with \(entry) (\(list.source.path), line \(list.lines[entry] ?? 0))")
            }
            for item in engine.exceptions(for: name, at: ctx.env.now()) { ctx.out("\(list.source.id): exception \(item.exception.id) leaves \(name) out") }
        }
        ctx.out(deniers.isEmpty ? "No list of the folder blocks \(name)." : "Blocked by: " + deniers.joined(separator: ", "))
    }

    // MARK: comparing and applying

    private static func compare(_ folder: Folder, _ args: ParsedArguments, _ ctx: CommandContext) async throws {
        let service = try ctx.service()
        let snapshot = try await service.configuration(includeBlocklistRules: true)
        let plan = try plan(folder, snapshot)
        noteMissingSuffixes(ctx)
        if args.flag("json") {
            struct Report: Codable {
                var approvalCode: String
                var changes: Bool
                var unblocks: Bool
                var added: [String: [String]]
                var removed: [String: [String]]
                var newlyBlocked: [String]
                var newlyUnblocked: [String]
                var partlyUnblocked: [String]
                var alsoAllowedByRules: [AllowedListName]
                var rejectedLines: [String: [Int]]
            }
            func byList(_ names: (PolicyFilePlan.ListChange) -> [String]) -> [String: [String]] {
                Dictionary(uniqueKeysWithValues: plan.lists.map { ($0.list.source.id, names($0)) })
            }
            let report = Report(
                approvalCode: try plan.approvalCode(), changes: !plan.isEmpty, unblocks: plan.weakens, added: byList(\.added), removed: byList(\.removed),
                newlyBlocked: plan.newlyBlocked, newlyUnblocked: plan.newlyUnblocked,
                partlyUnblocked: plan.partlyUnblocked,
                alsoAllowedByRules: try plan.allowedNames(in: snapshot.configuration, now: ctx.env.now()),
                rejectedLines: Dictionary(uniqueKeysWithValues: plan.lists.map { ($0.list.source.id, $0.list.rejectedLines) }))
            return ctx.out(try Format.json(report))
        }
        let titles = try await GroupNames.load(from: service, for: snapshot.configuration.policy.groups ?? [])
        try PolicyFileReport(args: args, ctx: ctx, titles: titles).print(plan, snapshot)
        if plan.isEmpty { return }
        try await showRecentEffect(plan, snapshot, service, args, ctx)
        if folder.file.mode == .preview { return ctx.out("The mode is preview, so it cannot be applied.") }
        ctx.out("Nothing was changed. To apply exactly this:\n  " + (try command(folder.path, plan)))
    }

    /// Hosts that programs reached in the last week and that the lists would block from now on.
    private static func showRecentEffect(
        _ plan: PolicyFilePlan, _ snapshot: ConfigurationSnapshot, _ service: any ServiceAPI, _ args: ParsedArguments, _ ctx: CommandContext
    ) async throws {
        guard !plan.newlyBlocked.isEmpty else { return }
        let profile = snapshot.activeProfileID
        func matcher(_ configuration: Configuration) throws -> DNSBlockMatcher {
            DNSBlockMatcher(engine: try PolicyEngine(policy: configuration.policy(forProfile: profile)))
        }
        let before = try matcher(snapshot.configuration)
        let after = try matcher(plan.applied(to: snapshot.configuration))
        let now = ctx.env.now()
        var affected: [String] = []
        let page = 1000
        for offset in 0..<5 {
            var query = TrafficDestinationsQuery(limit: page, offset: offset * page)
            query.windowSeconds = 7 * 86_400
            query.outcome = .allowed
            guard let rows = try? await service.trafficDestinations(query) else {
                ctx.out("Effect on recent connections: the history cannot be read.")
                return
            }
            func isBlocked(_ host: String, by matcher: DNSBlockMatcher) -> Bool { matcher.decision(name: host, process: nil, now: now) != nil }
            for row in rows where isBlocked(row.host, by: after) && !isBlocked(row.host, by: before) {
                affected.append("\(row.host) (\((row.process as NSString).lastPathComponent))")
            }
            if rows.count < page { break }
        }
        show(affected, as: "reached in the last 7 days and blocked from now on", args, ctx)
        if affected.isEmpty { ctx.out("Nothing in the last 7 days of history would have been blocked by the new names.") }
    }

    private static func apply(_ folder: Folder, _ code: String, _ args: ParsedArguments, _ ctx: CommandContext) async throws {
        guard folder.file.mode == .enforce else { throw CLIError.failure("the policy file's mode is preview; set it to \"enforce\" to apply it") }
        let service = try ctx.service()
        let snapshot = try await service.configuration(includeBlocklistRules: true)
        let plan = try plan(folder, snapshot)
        guard !plan.isEmpty else { return ctx.out("Nothing to change.") }
        guard try plan.approvalCode() == code.lowercased() else {
            throw CLIError.failure("this is not the change that code stands for: a file or the lists in force changed since. Look at --diff again")
        }
        guard !plan.weakens || args.flag("allow-unblocking") else {
            throw CLIError.failure("something blocked now would get through (see --diff); add --allow-unblocking to agree")
        }
        let change = ConfigurationChange(expectedRevision: snapshot.revision, operations: operations(plan))
        guard try WireCoding.encoder.encode(change).count <= ConfigurationWire.maximumRequestBytes else {
            throw CLIError.failure("the changed lists are too long to send in one change (8 MiB)")
        }
        let managed = (snapshot.configuration.policy.groups ?? []).filter(PolicyFilePlan.isManaged).map(\.id)
        let previous = try PolicyFile.exporting(managed, of: snapshot.configuration)
        let previousPath = (folder.directory as NSString).appendingPathComponent("previous/policy.json")
        try write(previous, to: "previous/policy.json", in: folder.directory, replacing: true, ctx)
        let result = try await service.updateConfiguration(change)
        ctx.out("Applied (revision \(result.revision)).")
        let back = try PolicyFilePlan(previous.file, lists: lists(of: previous), current: plan.applied(to: snapshot.configuration))
        if !back.isEmpty { ctx.out("To go back:\n  " + (try command(previousPath, back))) }
    }

    private static func plan(_ folder: Folder, _ snapshot: ConfigurationSnapshot) throws -> PolicyFilePlan {
        do { return try PolicyFilePlan(folder.file, lists: folder.lists, current: snapshot.configuration) } catch let error as PolicyFileError {
            throw CLIError.failure("\(folder.path) cannot be used:\n\(error)")
        }
    }
    private static func operations(_ plan: PolicyFilePlan) -> [ConfigurationOperation] {
        var operations = plan.newProfiles.map(ConfigurationOperation.upsertProfile)
        for change in plan.lists where change.isChange {
            let sameNames = !change.isNew && change.added.isEmpty && change.removed.isEmpty
            operations.append(sameNames ? .upsertGroup(change.group) : .replaceNameList(group: change.group, names: change.list.names))
        }
        return operations + plan.removedLists.map { .deleteGroup(id: $0.id, deleteRules: true) }
    }
    private static func command(_ path: String, _ plan: PolicyFilePlan) throws -> String {
        let quoted = "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        return "openconnection policy-file \(quoted) --apply \(try plan.approvalCode())" + (plan.weakens ? " --allow-unblocking" : "")
    }

    // MARK: writing

    private static func export(to path: String, _ args: ParsedArguments, _ ctx: CommandContext) async throws {
        let service = try ctx.service()
        let snapshot = try await service.configuration(includeBlocklistRules: true)
        let all = (snapshot.configuration.policy.groups ?? []).filter(\.isBlocklist)
        let names = try await GroupNames.load(from: service, for: all)
        let wanted = try args.all("list").map { try ManagementCommands.match($0, in: all.map { ($0.id, names[$0.id]) }, what: "blocklist") }
        let chosen = wanted.isEmpty ? all.filter(PolicyFilePlan.isManaged).map(\.id) : wanted
        guard !chosen.isEmpty else { throw CLIError.failure("no list came from a policy file; name blocklists with --list") }
        let export: PolicyFile.Export
        do { export = try PolicyFile.exporting(chosen, of: snapshot.configuration) } catch let error as PolicyFileError {
            throw CLIError.failure("\(error)")
        }
        let folder = (path as NSString).deletingLastPathComponent
        for name in [(path as NSString).lastPathComponent] + export.file.lists.map(\.path) where try ctx.env.listFileExists(name, folder) {
            throw CLIError.failure("there is a file \(name) already; choose another folder")
        }
        try write(export, to: (path as NSString).lastPathComponent, in: folder, replacing: false, ctx)
        ctx.out("Wrote \(path) and \(export.file.lists.count) lists beside it.")
        for loss in export.losses { ctx.err("Not in the file: \(loss)") }
    }
    /// Writes the policy file as `path` below `folder` and its lists beside it.
    private static func write(_ export: PolicyFile.Export, to path: String, in folder: String, replacing: Bool, _ ctx: CommandContext) throws {
        let beside = (path as NSString).deletingLastPathComponent
        for list in export.file.lists {
            let place = (beside as NSString).appendingPathComponent(list.path)
            try ctx.env.writeListFile(PolicyFileList.text(export.names[list.path] ?? []), place, folder, replacing)
        }
        try ctx.env.writeListFile(export.file.serialized(), path, folder, replacing)
    }
    private static func lists(of export: PolicyFile.Export) throws -> [PolicyFileList] {
        try export.file.lists.map { try PolicyFileList($0, data: PolicyFileList.text(export.names[$0.path] ?? [])) }
    }

    /// `items` below their count: the first ten, or all of them with `--verbose`.
    static func show(_ items: [String], as title: String, _ args: ParsedArguments, _ ctx: CommandContext) {
        guard !items.isEmpty else { return }
        ctx.out("  \(items.count) \(title):")
        let shown = args.flag("verbose") ? items : Array(items.prefix(10))
        for item in shown { ctx.out("    \(item)") }
        if shown.count < items.count { ctx.out("    and \(items.count - shown.count) more (--verbose shows all)") }
    }
}
